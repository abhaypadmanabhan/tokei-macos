# Provider identity artwork

Permission basis: Abhay directed Tokei to use real provider logos and official marks, following each provider’s usage rules, in [GitHub #114 on Dec 7, 2026 at 18:53Z](https://github.com/abhaypadmanabhan/tokei-macos/issues/114#issuecomment-7492753487). The Factory Lead confirmed that direction as the basis for this use on Dec 12 in Paperclip TOK-23 (comment `96eb8893-21b6-48dc-8a72-898265ea1e2d`).

Checked 2026-12-11. Marks belong to their respective owners. Tokei uses them only
as secondary identifiers of the source being tracked, without endorsement or
partnership. Asset SVG paths and colours come from official downloads, rendered as original
images (never templates or tinted). OpenAI uses a tighter viewport around the
unchanged paths: 134 134 448 448 within the original 716×716 artboard. This leaves
approximately 45 units of internal margin around the 358-unit mark; the row slot
and gap provide additional surrounding space. D&Q must verify spacing in context.
The catalog preserves vectors and selects supplied light/dark artwork. Claude's kit supplies one Clay Spark SVG; the same
original is used for both appearances. Antigravity's full-colour SVG loses blur
filters in the asset compiler. The Antigravity metadata now selects the official asset,
but the PNG conversion is pending Design & QA; this draft must not merge with the SVG catalog.
The original full-colour/white SVGs remain in the catalog until that conversion.

Available renderable marks appear at every ProviderIcon size except OpenCode,
whose minimum 16×20 mark plus clear space needs a 40pt slot. Monograms use ordinary text in
plain ink2 at a fixed 10pt system semibold font in an 18pt minimum slot.

| Provider | Official source checked | Decision / remaining monogram reason |
| --- | --- | --- |
| Claude Code | https://www.anthropic.com/press-kit ; https://www.anthropic.com/legal/trademark-guidelines | Official Claude Spark, not the Anthropic letter symbol. Guidelines require prior approval of materials; Abhay's Dec 7 direction on #114 and Factory Lead confirmation recorded in TOK-23 are the basis for this use. |
| Codex / OpenAI | https://openai.com/brand/ ; https://cdn.openai.com/brand/openai-logos.zip | Official black/white Blossom with tighter viewport and unchanged paths; secondary identification of OpenAI, no claim of a Codex-specific mark. |
| Cursor | https://cursor.com/brand | Official standalone 2D cube, supplied light/dark variants. |
| Antigravity | https://antigravity.google/press/ | Official mark selected; rendered PNGs pending Design & QA. Asset compilation drops the full-colour SVG blur filters; do not merge until the conversion preserves them. |
| Cline | https://cline.bot/brand | Official standalone Bot, supplied light/dark variants. |
| OpenCode | https://opencode.ai/brand | Original logo requires 16×20 minimum, 4:5 aspect, 4px steps and two strokes of clear space; retained at ≥40pt. Smaller slots keep Oc because the minimum and clear space cannot fit. |
| Gemini | https://about.google/brand-resource-center/products-and-services/ | No downloadable Gemini standalone kit established in the published product resources; keep Gm. Do not extract a website/app icon or substitute other art. |
| Copilot | https://github.com/logos ; https://brand.github.com/brand-identity/copilot ; https://brand.github.com/GitHub_Logos.zip | Keep Cp: current rules require product lockups; standalone logo is deprecated and mascot retired. Previously inspected public ZIP has GitHub assets, no current Copilot lockup. |
| Grok | https://x.ai/legal/brand-guidelines (redirects to https://spacexsi.com/legal/brand-guidelines) ; https://spacexsi.com/images/brand/spacex-logos-svg.zip | Keep Gk: previously inspected current kit contains SpaceX marks only, no Grok standalone mark. Do not substitute a company mark. |

## Committed artwork

The SHA-256 values cover the exact committed SVG bytes. ZIP entries below were
copied byte for byte except OpenAI's documented viewport adjustment. OpenCode
originals are retained. No ProviderMarks files, Simple Icons,
traced artwork or app-icon extracts are used by ProviderIcon.

| Catalog file | Source URL | ZIP entry / original | SHA-256 |
| --- | --- | --- | --- |
| `provider_claude.imageset/light.svg` | https://www.anthropic.com/press-kit | `Anthropic media resources/Anthropic logos/Claude logos/3 Claude Spark/SVG/Claude Spark - Clay.svg` | `6d53db4be375e899c937c26cf16684a80d6e869b1928d72b37748bef2560e219` |
| `provider_claude.imageset/dark.svg` | https://www.anthropic.com/press-kit | `Anthropic media resources/Anthropic logos/Claude logos/3 Claude Spark/SVG/Claude Spark - Clay.svg` | `6d53db4be375e899c937c26cf16684a80d6e869b1928d72b37748bef2560e219` |
| `provider_cursor.imageset/light.svg` | https://ptht05hbb1ssoooe.public.blob.vercel-storage.com/assets/brand/cursor-brand-assets.zip | `General Logos/Cube/SVG/CUBE_2D_LIGHT.svg` | `c483c02f78eb2619778fdd959e72a9adfac4844854472cd2653d4cbfd60e4d71` |
| `provider_cursor.imageset/dark.svg` | https://ptht05hbb1ssoooe.public.blob.vercel-storage.com/assets/brand/cursor-brand-assets.zip | `General Logos/Cube/SVG/CUBE_2D_DARK.svg` | `cd0e3e5d8991a4cdd4577f8896cd063105207665165c73e25a1ff918dd367eb7` |
| `provider_cline.imageset/light.svg` | https://cline.bot/assets/branding/brand/cline-brand-assets.zip | `cline-brand-assets/General Logos/Bot/SVG/BOT_LIGHT.svg` | `267e6a8fdc37e3ad3ebedf843584ad1b6b0fe62cde28cfa4c5702006184970bb` |
| `provider_cline.imageset/dark.svg` | https://cline.bot/assets/branding/brand/cline-brand-assets.zip | `cline-brand-assets/General Logos/Bot/SVG/BOT_DARK.svg` | `33a7e760026d2be27a27d6a360111c59014ff88cb50637899a68ccfe8eed131d` |
| `provider_antigravity.imageset/light.svg` | https://antigravity.google/assets/image/brand/antigravity-icon__full-color.svg | `Direct download` | `d775965ea1f8060538c15f758a3e22487317211fcb6051333b5e023f35aa726f` |
| `provider_antigravity.imageset/dark.svg` | https://antigravity.google/assets/image/brand/antigravity-icon__white.svg | `Direct download` | `5b8121138dcb017642ccf15d9f5cda738e61d8d70a12277c9cf5aeec3e575e81` |
| `provider_openai.imageset/light.svg` | https://cdn.openai.com/brand/openai-logos.zip | `OpenAI-logos/SVGs/OAI_OpenAI-Blossom_Black.svg` (viewport adjusted; paths unchanged) | `fb7d182a1605da9b2e8875ce397228497d1d565cfd6d6eed2f5b84629470d8e8` |
| `provider_openai.imageset/dark.svg` | https://cdn.openai.com/brand/openai-logos.zip | `OpenAI-logos/SVGs/OAI_OpenAI-Blossom_White.svg` (viewport adjusted; paths unchanged) | `642b9bbeaa3c0e3e2f181e92f3aad175e3e5db0fa19ee6101972bda5cf23289f` |
| `provider_opencode.imageset/light.svg` | https://opencode.ai/brand/files/opencode-logo-light.svg | `opencode-logo-light.svg` (existing original retained) | `0192e1384d474d2d2d4fef81c02bf6aa0d75d2d47b28a529e86c01a1664c842a` |
| `provider_opencode.imageset/dark.svg` | https://opencode.ai/brand/files/opencode-logo-dark.svg | `opencode-logo-dark.svg` (existing original retained) | `c6e736136fe3c57f98ea73228907c6ac7cc1ced6216ddef1feb637d84737a2b5` |

The older ProviderBrandMark sites in Burn, Value, Overview, detail and Add agent
remain follow-up scope; Agents and the Claude Live quota row now use ProviderIcon.

OpenAI original-download hashes before the viewport adjustment:

- Black: `75c1e9fffa5e8c437bec1d67197a73992bca45d166c6ff23215185dea8fae92a`
- White: `01d158767c4eec0e47bd617e67759c33da0accd1438be1a8d29dfdb99ce87285`

## Antigravity PNG conversion — pending Design & QA

The Engineer remote render on M4 at origin/dev `86205b59b0094bc7d271220d5899cbb71a81c747` failed because
`~/.factory/bin/factory-chrome` is absent there. No PNGs were generated or substituted.
Source SVG SHA-256 values are recorded above. Before merge, replace the catalog SVGs with
transparent light/dark PNGs at 20/40/60px (1x/2x/3x for 20pt), remove vector preservation,
and record the successful exact render command and each PNG SHA-256 here.
The new catalog assertions deliberately require those pending PNGs.
