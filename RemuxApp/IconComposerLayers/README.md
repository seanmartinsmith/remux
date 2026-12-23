# App Icon

The production app icon package lives at `../Remux.icon`. It holds two vector
layers on a near-black tile; the system adds the light along the tile's edge.
`remux-app-icon-master.svg` here is the same drawing flattened onto its tile,
for viewing and for exporting other sizes.

- `Assets/prompt.svg`: a shell prompt, `>` and `_`, drawn with a `42px` round
  stroke on a 1024 canvas, graphite from `#707072` down to `#363638`.
- `Assets/panel.svg`: a panel `914px` across, a shade lighter than the tile, with
  a `6px` rim that fades down its sides.
- `Assets/panes.svg` is upstream's drawing, not used here.
- Tile: `#141415` down to `#0A0A0B`, the same in light and Dark mode. `icon.json`
  states the Dark colours explicitly: left out, the system substitutes its own.
- Glass is off on both layers: it draws hard bright edges on the thin strokes.
