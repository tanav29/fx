//! Free.ai's fixed endpoint and default model. Kept apart from the transport
//! so configuration can name them without importing the gateway.

pub const base_url = "https://www.freeai.com/api/v1";

/// The model fx asks for when nothing names another one.
pub const default_model = "auto/coding:free";
