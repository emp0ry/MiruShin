# Catalog adapters

**English** · [Русский](metadata-content-safety.ru.md) · [日本語](metadata-content-safety.ja.md) · [Documentation](README.md)

ContentSafetyPolicy reads the raw labels saved in MediaItem.externalIds. Canonical provider, media kind and exact ID determine whose classification applies. Unowned legacy records retain restrictions. An unknown result remains unclassified. A missing poster never removes a record. Aliases and Russian translations are separate from canonical identity.

- AniList uses isAdult. Ineligible queries request false. Mixed results omit the constraint. A positive advanced filter requires access. A signed-in viewer must have a current matching displayAdultContent preference. Anonymous queries have no viewer option.
- MyAnimeList uses the nsfw selector for catalog requests and grades white, gray and black separately from anime age ratings. Gray with a recognized ordinary rating goes through the mature preference. Unrated gray uses the metadata opt-in. Black requires a matching MAL record on an opted-in independent build. Unclassified artwork stays hidden. Rx remains excluded. The separate tracker inventory preserves entries.
- TMDB supports include_adult on search and discovery. Regional movie release certifications and TV content ratings provide additional context where returned. A missing credential is a configuration issue.
- Shikimori enrichment keeps the primary classification. A translation or approximate title match never grants access. Exact alternate artwork must pass independent identity and asset checks.

Descriptions, titles, images, suggestions, sources and recorded playback have distinct decisions. Unsupported assets use placeholders. Primary records with insufficient evidence stay out of automatic catalogs. Durable records and portable journal entries survive changes. Client controls do not perform server admission, rights verification or legally required independent age verification.
