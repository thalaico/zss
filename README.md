# zss (ZenSurf fork)

zss is a [CSS](https://www.w3.org/Style/CSS/) cascade and layout engine written in
[Zig](https://ziglang.org/). This repository is the fork that the
[ZenSurf](https://github.com/thalaico/zensurf) browser engine uses as its CSS engine
(the `deps/zss` submodule there). It started from Chadwain Holness's
[zss](https://github.com/chadwain/zss) at `aca883a` ("update to zig 0.15.2",
2025-12-22); everything since 2026-03-13 is ZenSurf's work.

The fork is not a drop-in for upstream: its API follows what a browser needs (a
retained environment that is restyled and laid out again after DOM changes), and
upstream's OpenGL renderer is gone. ZenSurf paints the box tree with Cairo.

## How it is built

Every feature follows its specification, section by section, with the section cited
in the code; what is not done is rejected at parse time, never approximated. Each
area is measured against Chromium (ZenSurf's `tests/playwright/*-probe.cjs`, in
1/64 px where geometry is concerned) and against its WPT directory. ZenSurf's
`CLAUDE.md` holds the per-area notes, including what each area does not do yet.

## What the fork implements

| Area | Specification | Where |
| ---- | ------------- | ----- |
| Syntax, cascade, `@import` conditions | CSS Syntax 3, Cascading 4/5 | `syntax/`, `cascade.zig`, `Stylesheet.zig` |
| Cascade layers, nesting | Cascade 5 §6.4, CSS Nesting 1 | `Stylesheet.zig` |
| Custom properties, `var()` | CSS Variables 1 | `custom_properties.zig` |
| Registered custom properties (`@property`, typed computed values) | Properties and Values API 1 | `registered_properties.zig`, `custom_properties.zig` |
| Selectors, including `:is()` / `:where()` / `:not()` / `:has()`, invalidation sets for restyles | Selectors 4 | `selectors.zig`, `selectors/` |
| Values: lengths in Blink's LayoutUnit (1/64 px), `calc()` / `min()` / `max()` / `clamp()`, font-relative units | Values 4 | `values/`, `math.zig` |
| Media queries, `@supports`, container queries | Media Queries 4, Conditional 3/5 | `media.zig`, `containers.zig` |
| Block flow, margin collapsing, floats, positioning (absolute, fixed, relative, sticky) | CSS 2.1 §8–§10, Position 3 | `Layout/flow.zig`, `bfc.zig`, `positioned.zig` |
| Inline layout, `white-space`, line breaking, letter / word spacing | CSS 2.1 §10.8, Text 3 | `Layout/inline.zig`, `line_breaks.zig` |
| Flexbox | Flexible Box Layout 1 | `Layout/flex.zig` |
| Grid | Grid Layout 2 | `Layout/grid.zig` |
| Tables | CSS 2.1 §17, Tables 3 | `Layout/table.zig` |
| Sizing keywords, aspect ratios, `box-sizing` | Box Sizing 3/4 | `Layout/sizing.zig`, `flow.zig` |
| Replaced elements | CSS 2.1 §10.3.2 / §10.6.2 | `Layout/replaced.zig` |
| Transforms (2D) | Transforms 1/2 | `values/transform.zig` |
| Backgrounds, gradients (linear), `box-shadow`, `border-radius` | Backgrounds 3, Images 3 | `values/`, `property/parse.zig` |
| Animations: `@keyframes`, `animation-*` | Animations 1 | cascade's animations origin |
| Fonts: `@font-face`, `unicode-range`, per-character matching, system font fallback (host hook `Fonts.system_fallback`; emoji presentation, bitmap strikes, used fonts' line metrics), variable weights, web-font loading states | Fonts 4 | `Fonts.zig`, `font_face.zig`, `Layout/inline.zig` |
| Lists, `::marker`, counters, the predefined counter styles | Lists 3, Counter Styles 3 §6–§7 | `counters.zig`, `values/counter_styles.zig`, `Layout/markers.zig` |
| `details` boxes (summary, `::details-content`), `content-visibility: hidden` | HTML §15.5.4, Contain 2 §4 | `details.zig`, `Environment.zig` (box order), `Layout/flow.zig` |
| `contain` (size, inline-size, layout, style, paint), `contain-intrinsic-*` with the last remembered size, containment and body → viewport propagation | Contain 2 §2–§3, Contain 3, Sizing 4 §5.2 | `values/types.zig` `Containment`, `Layout/flow.zig`, `intrinsic.zig`, `replaced.zig`, `grid.zig` |
| `::before` / `::after`, `display: contents` | Pseudo 4, Display 3 | `Environment.zig` |
| Incremental work: restyle of what a change reaches, box reuse from the previous layout, paint-only changes in place | — (measured against full layouts) | `cascade.zig` `restyle`, `Layout/reuse.zig`, `Layout/relayout.zig` |

Text is shaped with HarfBuzz and measured with FreeType as Blink does (16.16
positions, 26.6 linear advances); case mapping and line breaking use ICU. All three
are system libraries (`harfbuzz_system.zig`, `icu_system.zig`).

## Removed from upstream

The OpenGL renderer (`source/render/`), the demo, the old test suite (`test/`) and
the stacking context tree (2026-12-04): painting order is the host's, computed from
computed styles.

## Building and testing

zss uses Zig 0.15.2. It is built as part of ZenSurf. On its own:

```sh
zig build test-units --build-file build.zig --cache-dir <a directory outside the repo>
```

The layout tests that matter live in ZenSurf: probes against Chromium, WPT
expectations, visual parity.

## License

See [LICENSE.md](LICENSE.md).
