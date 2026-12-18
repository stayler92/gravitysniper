# Spec Delta

## MODIFIED Requirements

### Requirement: Raylib-free Clay UI compositing and custom sprite rendering
The UI layer (`src/ui/`) SHALL have zero direct or transitive imports of `src/platform/` or Raylib, measuring text exclusively via `zrend.FontAtlas` and rendering Clay's `[]const clay.RenderCommand` slice—including rectangles, rounded borders, clipped scissor regions, text, and custom semantic sprite payloads (`UiSpriteId`) resolved by `ClayUiPass` against `GameRenderSchema` clip definitions—into `zrend.OrderedBatch`.

#### Scenario: Clay UI renders sprites and text through OrderedBatch
- **WHEN** Clay produces layout commands containing rounded cards, borders, text, scissor clips, and a custom `.sprite` command carrying a semantic `UiSpriteId` and animation time
- **THEN** `ClayUiPass` resolves the clip UV via `GameRenderSchema.clipDesc(...)` and emits all elements in strict Clay order into `OrderedBatch` using `zrend.FontAtlas` glyph quads and atlas UVs without calling Raylib directly or duplicating atlas grid coordinates inside `src/ui/`
