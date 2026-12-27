//! Request-level errors and their HTTP mapping.

use axum::{
    Json,
    extract::rejection::{JsonRejection, PathRejection, QueryRejection},
    http::{HeaderValue, StatusCode, header::RETRY_AFTER},
    response::{IntoResponse, Response},
};
use sparagne_core::{
    DomainError,
    sync::{ErrorBody, ErrorDetail},
};
use thiserror::Error;

/// Result of anything that can answer with an [`ErrorBody`].
pub type ApiResult<T> = Result<T, ApiError>;

/// A request-level failure: an HTTP status and the stable code clients match on.
#[derive(Clone, Debug, Error)]
#[error("{code}: {message}")]
pub struct ApiError {
    pub status: StatusCode,
    pub code: &'static str,
    pub message: String,
    /// Seconds before trying again, sent as `Retry-After`.
    pub retry_after: Option<u64>,
}

impl ApiError {
    #[must_use]
    pub fn new(status: StatusCode, code: &'static str, message: impl Into<String>) -> Self {
        Self {
            status,
            code,
            message: message.into(),
            retry_after: None,
        }
    }

    #[must_use]
    pub fn invalid_request(message: impl Into<String>) -> Self {
        Self::new(StatusCode::BAD_REQUEST, "invalid_request", message)
    }

    #[must_use]
    pub fn unauthorized() -> Self {
        Self::new(
            StatusCode::UNAUTHORIZED,
            "unauthorized",
            "authentication required",
        )
    }

    #[must_use]
    pub fn forbidden() -> Self {
        Self::new(StatusCode::FORBIDDEN, "forbidden", "not allowed")
    }

    #[must_use]
    pub fn author_mismatch() -> Self {
        Self::new(
            StatusCode::FORBIDDEN,
            "author_mismatch",
            "the author of a command must be the authenticated user",
        )
    }

    #[must_use]
    pub fn registration_disabled() -> Self {
        Self::new(
            StatusCode::FORBIDDEN,
            "registration_disabled",
            "registration is disabled on this server",
        )
    }

    /// Everything the caller may not see is a blind 404.
    #[must_use]
    pub fn not_found() -> Self {
        Self::new(StatusCode::NOT_FOUND, "not_found", "not found")
    }

    /// No such invite: never issued, revoked, or to a vault deleted since.
    /// Its own code, so an app tells it from a server without invites.
    #[must_use]
    pub fn invite_invalid() -> Self {
        Self::new(
            StatusCode::NOT_FOUND,
            "invite_invalid",
            "this invite is not valid",
        )
    }

    #[must_use]
    pub fn invite_expired() -> Self {
        Self::new(StatusCode::GONE, "invite_expired", "this invite expired")
    }

    #[must_use]
    pub fn invite_used() -> Self {
        Self::new(
            StatusCode::GONE,
            "invite_used",
            "this invite was already used",
        )
    }

    #[must_use]
    pub fn already_member() -> Self {
        Self::new(
            StatusCode::CONFLICT,
            "already_member",
            "already a member of this vault",
        )
    }

    #[must_use]
    pub fn already_exists(message: impl Into<String>) -> Self {
        Self::new(StatusCode::CONFLICT, "already_exists", message)
    }

    /// A rate limit tripped: `429` with `Retry-After`.
    #[must_use]
    pub fn too_many_requests(retry_after: u64) -> Self {
        Self {
            retry_after: Some(retry_after),
            ..Self::new(
                StatusCode::TOO_MANY_REQUESTS,
                "too_many_requests",
                format!("too many attempts, retry in {retry_after} seconds"),
            )
        }
    }

    /// Logs the detail and answers with a generic message.
    #[must_use]
    pub fn internal(detail: impl AsRef<str>) -> Self {
        tracing::error!(detail = detail.as_ref(), "internal error");
        Self::new(
            StatusCode::INTERNAL_SERVER_ERROR,
            "storage_error",
            "internal error",
        )
    }
}

impl From<DomainError> for ApiError {
    fn from(err: DomainError) -> Self {
        let status = match err {
            DomainError::NotFound(_) => StatusCode::NOT_FOUND,
            DomainError::AlreadyExists(_) => StatusCode::CONFLICT,
            DomainError::Forbidden(_) => StatusCode::FORBIDDEN,
            DomainError::Storage(_) => return Self::internal(err.to_string()),
            _ => StatusCode::BAD_REQUEST,
        };
        Self::new(status, err.code(), err.to_string())
    }
}

impl From<rusqlite::Error> for ApiError {
    fn from(err: rusqlite::Error) -> Self {
        Self::internal(err.to_string())
    }
}

/// A body, path or query the extractors of [`crate::extract`] could not read:
/// `400 invalid_request` with axum's explanation.
impl From<JsonRejection> for ApiError {
    fn from(rejection: JsonRejection) -> Self {
        Self::invalid_request(rejection.body_text())
    }
}

impl From<PathRejection> for ApiError {
    fn from(rejection: PathRejection) -> Self {
        Self::invalid_request(rejection.body_text())
    }
}

impl From<QueryRejection> for ApiError {
    fn from(rejection: QueryRejection) -> Self {
        Self::invalid_request(rejection.body_text())
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let body = ErrorBody {
            error: ErrorDetail {
                code: self.code.to_string(),
                message: self.message,
            },
        };
        let mut response = (self.status, Json(body)).into_response();
        if let Some(seconds) = self.retry_after {
            response
                .headers_mut()
                .insert(RETRY_AFTER, HeaderValue::from(seconds));
        }
        response
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn domain_errors_keep_their_status_and_code() {
        let cases = [
            (DomainError::NotFound("x".into()), StatusCode::NOT_FOUND),
            (DomainError::AlreadyExists("x".into()), StatusCode::CONFLICT),
            (DomainError::Forbidden("x".into()), StatusCode::FORBIDDEN),
            (
                DomainError::InvalidName("x".into()),
                StatusCode::BAD_REQUEST,
            ),
            (
                DomainError::Storage("x".into()),
                StatusCode::INTERNAL_SERVER_ERROR,
            ),
        ];
        for (err, status) in cases {
            let code = err.code();
            let api = ApiError::from(err);
            assert_eq!((api.status, api.code), (status, code));
        }
    }

    #[test]
    fn too_many_requests_sends_retry_after() {
        let response = ApiError::too_many_requests(42).into_response();
        assert_eq!(response.status(), StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(
            response.headers().get(RETRY_AFTER),
            Some(&HeaderValue::from(42_u64))
        );
    }

    #[test]
    fn other_errors_send_no_retry_after() {
        let response = ApiError::forbidden().into_response();
        assert!(response.headers().get(RETRY_AFTER).is_none());
    }
}
