/++
 + Semantic token roles produced by the tokenizer, their stable string names
 + (used in JSON spans and `--tok-<role>` CSS properties), contrast floor
 + classes, and role groups for enabling or disabling families of roles.
 +/
module shellcolorizer.roles;

@safe:

/// Every role a span can carry. String names are in `roleNames`.
enum Role : ubyte
{
    plain,
    timestamp,
    duration,
    path,
    url,
    uuid,
    ip,
    number,
    flag,
    string_,
    keyword,
    key,
    value,
    pointer,
    process,
    httpMethod,
    httpStatus2xx,
    httpStatus3xx,
    httpStatus4xx,
    httpStatus5xx,
    levelError,
    levelWarn,
    levelInfo,
    levelDebug,
    levelTrace,
    levelSuccess,
    diffAdd,
    diffDel,
    diffHunk,
    ansi,
}

/// Number of roles.
enum size_t roleCount = Role.max + 1;

/// Stable, kebab-case role names (JSON `role`, CSS `--tok-<name>`).
immutable string[roleCount] roleNames = [
    "plain", "timestamp", "duration", "path", "url", "uuid", "ip", "number", "flag",
    "string", "keyword", "key", "value", "pointer", "process", "http-method",
    "http-status-2xx", "http-status-3xx", "http-status-4xx", "http-status-5xx",
    "level-error", "level-warn", "level-info", "level-debug", "level-trace", "level-success",
    "diff-add", "diff-del", "diff-hunk", "ansi",
];

/// The stable name of `r`.
string roleName(Role r) pure nothrow @nogc
{
    return roleNames[r];
}

/// Looks up a role by its stable name.
bool parseRole(const(char)[] name, out Role role) pure nothrow @nogc
{
    foreach (i, n; roleNames)
    {
        if (n == name)
        {
            role = cast(Role) i;
            return true;
        }
    }
    return false;
}

/// Which APCA floor a role must meet.
enum FloorClass : ubyte
{
    /// `|Lc| >= 45` by default: path, url, timestamp, number, flag, ...
    secondary,
    /// `|Lc| >= 60` by default: level-*, http-status-*, diff-*.
    primary,
}

/// The contrast floor class of `r`.
FloorClass floorClass(Role r) pure nothrow @nogc
{
    switch (r)
    {
    case Role.httpStatus2xx: .. case Role.httpStatus5xx:
    case Role.levelError: .. case Role.levelSuccess:
    case Role.diffAdd: .. case Role.diffHunk:
        return FloorClass.primary;
    default:
        return FloorClass.secondary;
    }
}

/// Families of roles that can be switched on or off together.
enum RoleGroup : ubyte
{
    time,
    network,
    path,
    identity,
    literal,
    keyValue,
    flag,
    level,
    diff,
    ansi,
}

/// Stable group names.
immutable string[RoleGroup.max + 1] roleGroupNames = [
    "time", "network", "path", "identity", "literal", "key-value", "flag", "level", "diff", "ansi",
];

/// Roles belonging to `g`.
immutable(Role)[] rolesInGroup(RoleGroup g) pure nothrow
{
    final switch (g)
    {
    case RoleGroup.time:
        return [Role.timestamp, Role.duration];
    case RoleGroup.network:
        return [Role.url, Role.ip, Role.httpMethod, Role.httpStatus2xx, Role.httpStatus3xx,
            Role.httpStatus4xx, Role.httpStatus5xx];
    case RoleGroup.path:
        return [Role.path];
    case RoleGroup.identity:
        return [Role.uuid, Role.pointer, Role.process];
    case RoleGroup.literal:
        return [Role.number, Role.string_, Role.keyword];
    case RoleGroup.keyValue:
        return [Role.key, Role.value];
    case RoleGroup.flag:
        return [Role.flag];
    case RoleGroup.level:
        return [Role.levelError, Role.levelWarn, Role.levelInfo, Role.levelDebug,
            Role.levelTrace, Role.levelSuccess];
    case RoleGroup.diff:
        return [Role.diffAdd, Role.diffDel, Role.diffHunk];
    case RoleGroup.ansi:
        return [Role.ansi];
    }
}

/++
 + Resolves a selector to roles. Accepts a role name (`url`), a group name
 + (`network`), or a role-name prefix (`level`, `http-status`, `diff`).
 + Returns an empty array when nothing matches.
 +/
Role[] parseRoleSelector(const(char)[] sel) pure nothrow
{
    Role exact;
    if (parseRole(sel, exact))
        return [exact];
    foreach (i, n; roleGroupNames)
        if (n == sel)
            return rolesInGroup(cast(RoleGroup) i).dup;
    Role[] result;
    if (sel.length)
        foreach (i, n; roleNames)
            if (n.length > sel.length && n[0 .. sel.length] == sel && n[sel.length] == '-')
                result ~= cast(Role) i;
    return result;
}

unittest
{
    assert(roleName(Role.string_) == "string");
    assert(roleName(Role.httpStatus4xx) == "http-status-4xx");
    Role r;
    assert(parseRole("diff-hunk", r) && r == Role.diffHunk);
    assert(!parseRole("nope", r));
    assert(floorClass(Role.levelWarn) == FloorClass.primary);
    assert(floorClass(Role.diffAdd) == FloorClass.primary);
    assert(floorClass(Role.httpStatus2xx) == FloorClass.primary);
    assert(floorClass(Role.path) == FloorClass.secondary);
    assert(parseRoleSelector("level").length == 6);
    assert(parseRoleSelector("http-status").length == 4);
    assert(parseRoleSelector("network").length == 7);
    assert(parseRoleSelector("url") == [Role.url]);
    assert(parseRoleSelector("bogus").length == 0);
    foreach (n; roleNames)
        assert(n.length);
}
