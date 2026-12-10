//! Free.ai, fx's OpenAI-compatible provider with a pasted API key.
//!
//! The route is the same Chat Completions adapter a custom connection uses
//! (`chat_completions.bundle`), with a fixed endpoint and one declared model.
//! The key is never held here: a request carries the credential fx resolved
//! from the key the person pasted (`freeai_api_key`).

const std = @import("std");
const definitions = @import("../core/config/configured_provider.zig");
const provider_catalog = @import("../core/auth/provider_catalog.zig");
const provider_set = @import("../core/gateway/provider_set.zig");
const model_provider = @import("../core/config/model_provider.zig");
const chat_completions = @import("chat_completions.zig");
const freeai_api_key = @import("../core/auth/freeai_api_key.zig");
const freeai_models = @import("freeai_models.zig");

const base_url = freeai_models.base_url;

/// The model fx asks for when nothing names another one.
const default_model = freeai_models.default_model;

/// `FREEAI_API_KEY` names the environment variable a person can set instead of
/// pasting a key; the request itself carries whichever credential resolved.
const api_key_env = freeai_api_key.env_name;

/// The connection, immutable for the life of the process. The credential is
/// never written into it.
const definition: definitions.Definition = .{
    .id = "freeai",
    .protocol = .@"openai-chat-completions",
    .base_url = base_url,
    .auth = .{ .bearer = api_key_env },
    .model_metadata = &.{
        .{
            .id = default_model,
            .supports_tool_use = true,
            .supports_vision = false,
        },
    },
};

/// The provider's complete route. A caller builds it per selection so the
/// adapter's context is this module's fixed definition.
pub fn bundle() provider_set.Bundle {
    var built = chat_completions.bundle(&definition);
    built.presentation = provider_catalog.find(.freeai);
    return built;
}

test "Free.ai names one OpenAI-compatible endpoint and one declared model" {
    try std.testing.expectEqualStrings("freeai", definition.id);
    try std.testing.expectEqual(definitions.Protocol.@"openai-chat-completions", definition.protocol);
    try std.testing.expectEqualStrings("https://www.freeai.com/api/v1", definition.base_url);
    const alloc = std.testing.allocator;
    const url = try definition.request_url(alloc);
    defer alloc.free(url);
    try std.testing.expectEqualStrings("https://www.freeai.com/api/v1/chat/completions", url);
    try std.testing.expectEqualStrings(default_model, definition.model_metadata[0].id);
    try std.testing.expect(!definition.fetch_models);
}

test "Free.ai's bundle presents itself and keeps a declared model catalog" {
    const built = bundle();
    try std.testing.expectEqualStrings("freeai", built.presentation.?.slug);
    try std.testing.expect(!built.capabilities.authoritative_model_catalog);
    try std.testing.expect(built.agent_stream != null);
    try std.testing.expect(built.model_catalog != null);
    try std.testing.expectEqual(model_provider.ProviderId.freeai, built.model_catalog.?.provider_id);
    const capabilities = built.model_catalog.?.lookupCapabilities(default_model).?;
    try std.testing.expectEqual(true, capabilities.supports_tool_use);
}
