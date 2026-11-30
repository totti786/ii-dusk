//! Reads length-prefixed frames in a task of its own.
//!
//! Adapted from asulwer/rquickshare (GPL-3.0). Reading inside `select!` is not
//! cancel-safe: when another branch wins after part of a length prefix has arrived,
//! those bytes are lost and the stream is out of step. With a reader task the handler
//! selects over channels only, and can keep sending while it still hears the peer.

use tokio::io::{AsyncRead, AsyncReadExt};
use tokio::sync::mpsc;

/// A frame as it came off the wire, still encrypted.
pub type RawFrame = Vec<u8>;

/// Longest frame accepted, so a peer cannot make us allocate without limit.
pub const SANE_FRAME_LENGTH: usize = 5 * 1024 * 1024;

/// The channel is bounded, so a slow handler slows the sender down instead of
/// buffering. The task ends when the receiver is dropped, even in the middle of a read.
pub fn spawn_frame_reader<R>(mut reader: R) -> mpsc::Receiver<RawFrame>
where
    R: AsyncRead + Unpin + Send + 'static,
{
    let (tx, rx) = mpsc::channel::<RawFrame>(4);

    tokio::spawn(async move {
        loop {
            let frame = tokio::select! {
                _ = tx.closed() => break,
                frame = read_frame(&mut reader) => frame,
            };
            let Some(frame) = frame else { break };
            if tx.send(frame).await.is_err() {
                break;
            }
        }
    });

    rx
}

/// One frame, or `None` once the connection is finished: end of stream, a read
/// error, or a length we refuse.
async fn read_frame<R>(reader: &mut R) -> Option<RawFrame>
where
    R: AsyncRead + Unpin,
{
    let mut length_buf = [0u8; 4];
    reader.read_exact(&mut length_buf).await.ok()?;

    let length = u32::from_be_bytes(length_buf) as usize;
    if length > SANE_FRAME_LENGTH {
        error!("frame reader: refusing a frame of {length} bytes");
        return None;
    }

    let mut frame = vec![0u8; length];
    reader.read_exact(&mut frame).await.ok()?;
    Some(frame)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::AsyncWriteExt;

    #[tokio::test]
    async fn frames_split_across_writes_arrive_whole() {
        let (ours, mut theirs) = tokio::io::duplex(64);
        let mut frames = spawn_frame_reader(ours);
        for piece in [&[0u8, 0][..], &[0, 3, b'a'], &[b'b', b'c', 0, 0, 0, 1, b'd']] {
            theirs.write_all(piece).await.unwrap();
            tokio::task::yield_now().await;
        }
        drop(theirs);
        assert_eq!(frames.recv().await.unwrap(), b"abc");
        assert_eq!(frames.recv().await.unwrap(), b"d");
        assert!(frames.recv().await.is_none());
    }

    #[tokio::test]
    async fn oversized_frames_end_the_stream() {
        let (ours, mut theirs) = tokio::io::duplex(64);
        let mut frames = spawn_frame_reader(ours);
        theirs.write_all(&u32::MAX.to_be_bytes()).await.unwrap();
        assert!(frames.recv().await.is_none());
    }

    #[tokio::test]
    async fn reader_lets_go_once_the_handler_is_done() {
        use tokio::io::AsyncReadExt;
        let (ours, mut theirs) = tokio::io::duplex(64);
        let (read_half, write_half) = tokio::io::split(ours);
        let frames = spawn_frame_reader(read_half);
        drop(write_half);
        drop(frames);
        let mut buf = [0u8; 1];
        let n = tokio::time::timeout(std::time::Duration::from_secs(10), theirs.read(&mut buf))
            .await
            .expect("the reader kept the connection open")
            .unwrap();
        assert_eq!(n, 0);
    }
}
