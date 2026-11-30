use serde::{Deserialize, Serialize};
use tokio::net::{TcpListener, TcpStream};
use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::broadcast::{self, Sender};
use tokio::sync::mpsc::Receiver;
use tokio::sync::{watch, Semaphore};
use tokio_util::sync::CancellationToken;

use crate::channel::{ChannelDirection, ChannelMessage, TransferType};
use crate::errors::AppError;
use crate::hdl::info::TransferMetadata;
use crate::hdl::{InboundRequest, OutboundPayload, OutboundRequest, State, Visibility};
use crate::utils::RemoteDeviceInfo;

const INNER_NAME: &str = "TcpServer";

/// Inbound connections served at once; the rest are dropped at accept.
const MAX_INBOUND: usize = 16;

/// Quick Share is a LAN protocol: refuse peers that are not on a local network.
fn is_local_peer(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => v4.is_private() || v4.is_loopback() || v4.is_link_local(),
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return v4.is_private() || v4.is_loopback() || v4.is_link_local();
            }
            let seg = v6.segments()[0];
            v6.is_loopback() || (seg & 0xfe00) == 0xfc00 || (seg & 0xffc0) == 0xfe80
        }
    }
}

#[derive(Debug, Deserialize, Serialize)]
pub struct SendInfo {
    pub id: String,
    pub name: String,
    pub addr: String,
    pub ob: OutboundPayload,
}

pub struct TcpServer {
    endpoint_id: [u8; 4],
    tcp_listener: TcpListener,
    sender: Sender<ChannelMessage>,
    commands: Sender<ChannelMessage>,
    connect_receiver: Receiver<SendInfo>,
    visibility: watch::Receiver<Visibility>,
    inbound_slots: Arc<Semaphore>,
}

impl TcpServer {
    pub fn new(
        endpoint_id: [u8; 4],
        tcp_listener: TcpListener,
        sender: Sender<ChannelMessage>,
        commands: Sender<ChannelMessage>,
        connect_receiver: Receiver<SendInfo>,
        visibility: watch::Receiver<Visibility>,
    ) -> Result<Self, anyhow::Error> {
        Ok(Self {
            endpoint_id,
            tcp_listener,
            sender,
            commands,
            connect_receiver,
            visibility,
            inbound_slots: Arc::new(Semaphore::new(MAX_INBOUND)),
        })
    }

    pub async fn run(&mut self, ctk: CancellationToken) -> Result<(), anyhow::Error> {
        info!("{INNER_NAME}: service starting");
        let mut accept_errors: u32 = 0;

        loop {
            tokio::select! {
                _ = ctk.cancelled() => {
                    info!("{INNER_NAME}: tracker cancelled, breaking");
                    break;
                }
                Some(i) = self.connect_receiver.recv() => {
                    // Each send is its own task: a long transfer must not stop the
                    // listener from accepting, nor the next send from starting.
                    info!("{INNER_NAME}: sending: {}", i.id);
                    let (eid, sender, cctk) = (self.endpoint_id, self.sender.clone(), ctk.clone());
                    let commands = self.commands.subscribe();
                    tokio::spawn(Self::connect(eid, sender, commands, cctk, i));
                }
                r = self.tcp_listener.accept() => {
                    match r {
                        Ok((socket, remote_addr)) => {
                            accept_errors = 0;
                            // Nobody can learn our port unless we advertise it, so while
                            // hidden (or for a peer off the local network) just close.
                            if *self.visibility.borrow() == Visibility::Invisible
                                || !is_local_peer(remote_addr.ip())
                            {
                                debug!("{INNER_NAME}: dropped {remote_addr} (hidden or not local)");
                                continue;
                            }
                            let Ok(permit) = self.inbound_slots.clone().try_acquire_owned() else {
                                warn!("{INNER_NAME}: too many inbound connections, dropped {remote_addr}");
                                continue;
                            };
                            debug!("{INNER_NAME}: connection from {remote_addr}");
                            let csender = self.sender.clone();
                            let commands = self.commands.subscribe();
                            tokio::spawn(async move {
                                let _permit = permit;
                                Self::serve_inbound(socket, csender, commands).await;
                            });
                        },
                        Err(err) => {
                            // Usually fd exhaustion or a peer that reset mid-accept. Giving
                            // up here would leave a daemon that looks alive but receives
                            // nothing, so back off and keep listening.
                            accept_errors = accept_errors.saturating_add(1);
                            let wait = Duration::from_millis(100u64 << accept_errors.min(6));
                            error!("{INNER_NAME}: error accepting ({accept_errors}): {err}; retry in {wait:?}");
                            tokio::select! {
                                _ = ctk.cancelled() => break,
                                _ = tokio::time::sleep(wait) => {}
                            }
                        }
                    }
                }
            }
        }

        Ok(())
    }

    async fn serve_inbound(
        socket: TcpStream,
        csender: Sender<ChannelMessage>,
        commands: broadcast::Receiver<ChannelMessage>,
    ) {
        // A new name for every transfer, so nothing said about an earlier one applies.
        let id = format!("in-{:016x}", rand::random::<u64>());
        let mut ir = InboundRequest::new(socket, id.clone(), csender, commands);

        loop {
            let limit = ir.idle_limit();
            let failure = match tokio::time::timeout(limit, ir.handle()).await {
                Ok(Ok(())) => continue,
                Ok(Err(e)) => match failure_code(&e) {
                    Some(code) => {
                        if ir.state.state != State::Initial && !ir.state.state.is_terminal() {
                            error!("{INNER_NAME}: {id}: {e} ({:?})", ir.state.state);
                        }
                        code
                    }
                    None => break,
                },
                Err(_) => "timeout",
            };
            ir.fail(failure).await;
            break;
        }
    }

    pub async fn connect(
        endpoint_id: [u8; 4],
        sender: Sender<ChannelMessage>,
        commands: broadcast::Receiver<ChannelMessage>,
        ctk: CancellationToken,
        si: SendInfo,
    ) {
        let remote = RemoteDeviceInfo {
            device_type: crate::DeviceType::Unknown,
            name: si.name,
        };
        let socket = match si.ob.check() {
            Err(code) => Err(code),
            Ok(()) => {
                match tokio::time::timeout(Duration::from_secs(15), TcpStream::connect(&si.addr))
                    .await
                {
                    Ok(Ok(socket)) => Ok(socket),
                    Ok(Err(e)) => {
                        error!("{INNER_NAME}: {}: cannot connect: {e}", si.id);
                        Err("unreachable")
                    }
                    Err(_) => Err("unreachable"),
                }
            }
        };
        let socket = match socket {
            Ok(socket) => socket,
            Err(code) => {
                // Nothing has started, so say so here.
                let _ = sender.send(ChannelMessage {
                    id: si.id.clone(),
                    direction: ChannelDirection::LibToFront,
                    rtype: Some(TransferType::Outbound),
                    state: Some(State::Disconnected),
                    meta: Some(TransferMetadata {
                        id: si.id,
                        source: Some(remote),
                        files: Some(si.ob.files()),
                        ..Default::default()
                    }),
                    error: Some(code.to_owned()),
                    ..Default::default()
                });
                return;
            }
        };

        let mut or = OutboundRequest::new(
            endpoint_id,
            socket,
            si.id.clone(),
            sender,
            commands,
            si.ob,
            remote,
        );

        // Send connection request, then UKEY init
        let opened = async {
            or.send_connection_request().await?;
            or.send_ukey2_client_init().await
        }
        .await;
        if let Err(e) = opened {
            error!("{INNER_NAME}: {}: {e}", si.id);
            or.fail("lost").await;
            return;
        }

        loop {
            let limit = or.idle_limit();
            let step = tokio::select! {
                _ = ctk.cancelled() => {
                    info!("{INNER_NAME}: tracker cancelled, breaking");
                    break;
                },
                step = tokio::time::timeout(limit, or.handle()) => step,
            };
            let failure = match step {
                Ok(Ok(())) => continue,
                Ok(Err(e)) => match failure_code(&e) {
                    Some(code) => {
                        if !or.state.state.is_terminal() {
                            error!("{INNER_NAME}: {}: {e} ({:?})", si.id, or.state.state);
                        }
                        code
                    }
                    None => break,
                },
                Err(_) => "timeout",
            };
            or.fail(failure).await;
            break;
        }
    }
}

/// The reason to report for an error, or `None` when the session simply ended.
fn failure_code(e: &anyhow::Error) -> Option<&'static str> {
    match e.downcast_ref::<AppError>() {
        Some(AppError::NotAnError) => None,
        Some(AppError::Failed(code)) => Some(code),
        None => Some("lost"),
    }
}
