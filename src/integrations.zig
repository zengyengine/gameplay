//! Optional Character and Navigation hooks.
//!
//! Gameplay does not import those packages. When a hook is absent, the caller
//! supplies positions and performs movement from the destination returned by
//! Smart Objects.

const math = @import("math");

/// Optional character pose lookup.
pub const Character = struct {
    context: *anyopaque,
    /// Returns the world position of `owner`, or null when the owner is unknown.
    position: *const fn (*anyopaque, u64) ?math.Vec3,
};

/// Optional navigation request.
pub const Navigation = struct {
    context: *anyopaque,
    /// Asks navigation to move `owner` toward `destination`. Returns false when the request is rejected.
    move_to: *const fn (*anyopaque, u64, math.Vec3) bool,
};

/// Reads a character position, or `fallback` when the character hook is absent or unknown.
pub fn positionOr(character: ?Character, owner: u64, fallback: math.Vec3) math.Vec3 {
    const hook = character orelse return fallback;
    return hook.position(hook.context, owner) orelse fallback;
}

/// Requests a navigation move. Returns false when navigation is absent or rejects the request.
pub fn requestMove(navigation: ?Navigation, owner: u64, destination: math.Vec3) bool {
    const hook = navigation orelse return false;
    return hook.move_to(hook.context, owner, destination);
}

test "missing character and navigation hooks use the documented fallback" {
    const fallback = math.Vec3{ 1, 2, 3 };
    const position = positionOr(null, 4, fallback);
    if (position[0] != 1 or position[1] != 2 or position[2] != 3) return error.UnexpectedFallback;
    if (requestMove(null, 4, fallback)) return error.UnexpectedMove;
}
