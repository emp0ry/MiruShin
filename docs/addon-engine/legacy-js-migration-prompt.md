# Reusable AI prompt for an authorized Legacy JS addon migration

**English** · [Русский](legacy-js-migration-prompt.ru.md) · [日本語](legacy-js-migration-prompt.ja.md) · [Documentation](../README.md)

Copy the following prompt and attach the Legacy JS manifest, module source, and any
authorized test fixtures.

> Convert the attached authorized Legacy JS module into a standalone HTTP server
> addon. Use the official Stremio Addon SDK protocol and the in-repository
> MiruShin Extended v1 specification and schema. Preserve the module’s
> supported, authorized catalog, search, metadata, episode, stream, subtitle,
> chapter, page, and timing behavior. Use independent server execution and a
> standard Stremio manifest. Use the MiruShin namespace only for extension
> resources. Keep stable media IDs and document the crosswalk from the old
> IDs. Preserve provider IDs and explicit episode numbering. Match OP/ED
> against a verified video release and duration. Leave ambiguous mappings
> unresolved and report the reason.
>
> First inventory the functions and outbound dependencies and present the
> route mapping. Then implement it. Keep upstream credentials in server-side
> secrets and avoid logging configured manifest URLs. Restrict network
> destinations and timeouts. Reject malformed inputs and limit response sizes.
> Use local mock fixtures and authorized media. Do not add infrastructure,
> bypass upstream access restrictions, or publish anything on my behalf.
>
> Deliver runnable server code, install and configure instructions, protocol
> fixtures, tests for empty and malformed data, failures and release
> mismatches, and a checklist of verified and unsupported functions. Use the
> provided repository conventions and keep changes confined to the addon.
