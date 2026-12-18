//! Interaction candidates, ranking, hold sessions, and validation at execution.
//!
//! This module depends only on `std`. Visibility, input, and prompts stay game-owned.
//! The SDK picking adapter lives in the optional Zengy plugin.

/// Candidates, eligibility rules, ranking, and prompt metadata.
pub const candidates = @import("candidates.zig");
/// Per-slot hold sessions with validation and execution boundaries.
pub const controller = @import("controller.zig");

pub const Candidate = candidates.Candidate;
pub const CandidateBuffer = candidates.CandidateBuffer;
pub const Provider = candidates.Provider;
pub const Visibility = candidates.Visibility;
pub const FailureReason = candidates.FailureReason;
pub const Prompt = candidates.Prompt;
pub const Definition = controller.Definition;
pub const Hooks = controller.Hooks;
pub const Controller = controller.Controller;
pub const Outcome = controller.Outcome;
pub const BeginResult = controller.BeginResult;

test {
    _ = candidates;
    _ = controller;
}
