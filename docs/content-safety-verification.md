# Distribution and content checks · private preview

**English** · [Русский](content-safety-verification.ru.md) · [日本語](content-safety-verification.ja.md) · [Documentation](README.md)

All valid profiles support ordinary guest browsing. Show mature content applies to mainstream mature classifications, including age-rated films and TV. A known underage signal or mandatory platform verification restricts that category. Provider-designated adult entries need a separate opt-in. Neither label guarantees source rights.

| Distribution | Eligible metadata routes | Adult-designated source behavior |
|---|---|---|
| Windows, macOS and Linux independent | Session declaration or eligible account plus opt-in | Watch or Read through enabled addons |
| Android and Android TV independent | Same | Same |
| Independent iOS | Same | Same, subject to actual platform availability |
| Official Web | Same | Eligible account or confirmed device, manually selected compatible addon |
| Microsoft Store and iOS notarized | Eligible account, session opt-in | Catalog only |
| Apple App Store and Google Play | Eligible account or confirmed supported device signal, session opt-in | Catalog only |

The guest choice applies to the current session. On independent clients the opt-in also enables sensitive artwork and user-installed sources. Eligible sensitive artwork defaults to blur. On Web a guest declaration only enables eligible catalog information. Explicit or prohibited labels remain blocked. Ordinary mature works use the normal player and reader path. Web also supports local reader imports through the optional Legacy sandbox and a paired personal Worker. For a reader marked `adult`, require account or device eligibility, explicit adult opt-in, approval of the individual module and activation. Keep covers hidden. Check that disabling the setting removes search results and stops reading. Marketplace and notarized builds exclude Legacy execution. The matrix describes product choices. Marketplace review is pending.

See [provider handling](metadata-content-safety.md), [content policy](../CONTENT_POLICY.md) and the separate private qualification matrix. Test both removal and restoration of visible entries, account changes, stale responses, cache reads, platform restrictions and missing provider preferences. Never use personal lists as disposable fixtures.
