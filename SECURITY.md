# Security reporting

**English** · [Русский](docs/translations/SECURITY.ru.md) · [日本語](docs/translations/SECURITY.ja.md) · [Documentation](docs/README.md)

Use [GitHub private vulnerability reporting](https://github.com/emp0ry/MiruShin/security/advisories/new) if available. If that page is unavailable, email [support@emp0ry.com](mailto:support@emp0ry.com) to request a private reporting channel. Include the affected version, component and impact. Use synthetic account data in reports and omit credentials, personal records and signed URLs.

The Flutter source, application packages, API contracts, and publishable project configuration are public. MiruShin ID authorizes each cloud operation against an active Supabase session. Cloud account and settings tables are private to PostgreSQL. Production decisions must depend on server-controlled state.

Run the [development checks](docs/mirushin-id-operations.md) with a disposable backend. Send unresolved findings and suspected historical credentials privately.

For an unsafe or infringing addon, use **Report addon** in the Addons menu or email support. The draft includes only the addon origin. Review it before sending and omit configuration paths, signed URLs, passwords or account information. Use the private vulnerability channel for bugs in MiruShin's permission or network boundaries. [Content reporting](LEGAL.md#copyright-and-content-reports)
