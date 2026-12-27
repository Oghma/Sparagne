//! Domain errors with stable codes.

use thiserror::Error;

/// Error returned by every core operation.
///
/// `code()` is stable and meant to reach the UI unchanged; the message is
/// for logs and developers.
#[derive(Error, Debug, Clone, PartialEq, Eq, uniffi::Error)]
#[uniffi(flat_error)]
pub enum DomainError {
    #[error("insufficient funds in flow '{0}'")]
    InsufficientFunds(String),
    #[error("cap reached on flow '{0}'")]
    MaxBalanceReached(String),
    #[error("{0} not found")]
    NotFound(String),
    #[error("'{0}' already exists")]
    AlreadyExists(String),
    #[error("invalid amount: {0}")]
    InvalidAmount(String),
    #[error("invalid name: {0}")]
    InvalidName(String),
    #[error("invalid flow: {0}")]
    InvalidFlow(String),
    #[error("currency mismatch: {0}")]
    CurrencyMismatch(String),
    #[error("invalid command: {0}")]
    InvalidCommand(String),
    #[error("invalid cursor: {0}")]
    InvalidCursor(String),
    /// The author may not do this: a command reserved to the vault's owner
    /// sent by someone else. Same code the server uses for HTTP 403.
    #[error("forbidden: {0}")]
    Forbidden(String),
    #[error("storage error: {0}")]
    Storage(String),
}

impl DomainError {
    /// [`DomainError::InvalidCommand`] with `message`.
    pub(crate) fn invalid_command(message: impl Into<String>) -> Self {
        Self::InvalidCommand(message.into())
    }

    /// [`DomainError::NotFound`] for `what`, e.g. `"wallet"`.
    pub(crate) fn not_found(what: impl Into<String>) -> Self {
        Self::NotFound(what.into())
    }

    /// Stable snake_case code for clients.
    #[must_use]
    pub const fn code(&self) -> &'static str {
        match self {
            Self::InsufficientFunds(_) => "insufficient_funds",
            Self::MaxBalanceReached(_) => "max_balance_reached",
            Self::NotFound(_) => "not_found",
            Self::AlreadyExists(_) => "already_exists",
            Self::InvalidAmount(_) => "invalid_amount",
            Self::InvalidName(_) => "invalid_name",
            Self::InvalidFlow(_) => "invalid_flow",
            Self::CurrencyMismatch(_) => "currency_mismatch",
            Self::InvalidCommand(_) => "invalid_command",
            Self::InvalidCursor(_) => "invalid_cursor",
            Self::Forbidden(_) => "forbidden",
            Self::Storage(_) => "storage_error",
        }
    }
}

/// [`DomainError::InvalidCommand`] with `message` when `refused` holds.
pub(crate) fn refuse_if(refused: bool, message: &str) -> Result<(), DomainError> {
    if refused {
        return Err(DomainError::invalid_command(message));
    }
    Ok(())
}

/// [`DomainError::InvalidAmount`] with `message` when `refused` holds.
pub(crate) fn refuse_amount_if(
    refused: bool,
    message: impl std::fmt::Display,
) -> Result<(), DomainError> {
    if refused {
        return Err(DomainError::InvalidAmount(message.to_string()));
    }
    Ok(())
}

impl From<rusqlite::Error> for DomainError {
    fn from(err: rusqlite::Error) -> Self {
        Self::Storage(err.to_string())
    }
}

impl From<serde_json::Error> for DomainError {
    fn from(err: serde_json::Error) -> Self {
        Self::Storage(format!("payload: {err}"))
    }
}
