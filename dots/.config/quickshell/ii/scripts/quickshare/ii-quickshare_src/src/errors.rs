#[derive(Debug)]
pub enum AppError {
    /// The session is over and its final state has already been reported.
    NotAnError,
    /// The transfer failed; the code says why and is passed on to the front end.
    Failed(&'static str),
}

impl std::fmt::Display for AppError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NotAnError => write!(f, "not an error"),
            Self::Failed(code) => write!(f, "transfer failed: {code}"),
        }
    }
}

impl std::error::Error for AppError {}
