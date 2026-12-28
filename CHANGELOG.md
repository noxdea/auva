# Changelog

## Unreleased

- Read `a98-rgb`, `rec2020`, and `prophoto-rgb` colors with a negative component, which stopped loading with a `TypeError`.

## 0.2.2 — 2026-12-28

- Read colors in every W3C color space, such as `oklch`, `lab`, `hsl`, and `display-p3`. They needed a `hex` fallback before.
- Suggest the nearest readable color for each pair that fails `--check`, and return it as `Contrast#suggestion`.

## 0.2.1 — 2026-12-24

- Reject malformed JSONC instead of silently loading the part that could be recovered.
- Report the source line of an unknown `extends` value.
- Reject non-finite numbers, unknown easing names, nonpositive typography numbers, and negative shadow blur or spread at load time instead of failing while rendering.
- Read W3C Design Tokens (DTCG) files, and refer to other tokens with `{palette.blue}`. Groups outside the theme categories can hold a palette.
- Accept `px`, `rem`, `ms`, and `s` units.
- Label each color with its name and value in the preview and the exported `colors.png`.
- Composite transparent colors before measuring contrast.
- Draw the titles, labels, and samples that exported PNG sheets were missing.
- Add `--category` to preview or export one category.
- Repeat the contrast check and export on each change under `--watch`, print load errors, and stop cleanly on Ctrl+C.
- Report missing arguments and unreadable or unwritable paths without a backtrace, and honor `--no-watch` in the native preview.
- Keep watching by modification time when native file watching is unavailable.
- Draw text in the native preview window, which showed only shapes.

## 0.2.0 — 2026-09-25

- Validate CodeEditor syntax tokens against Zaniah theme scopes.

## 0.1.0 - 2026-09-20

- Initial release.
