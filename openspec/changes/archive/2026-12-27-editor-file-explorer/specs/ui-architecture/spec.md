## ADDED Requirements

### Requirement: Exclusive text editing
UI SHALL accept bounded per-frame UTF-8 and editing keys independently of platform imports. A reusable single-line TextField SHALL display a caret and inline validation errors, handle repeated editing keys and exclusively capture keyboard commands while focused.

#### Scenario: Headless editing
- **WHEN** synthetic frames insert multibyte text and exercise Left, Right, Home, End, Backspace and Delete with repeats
- **THEN** the caret and deletions respect character boundaries and capacity never splits an encoded character

#### Scenario: Invalid commit
- **WHEN** Enter submits invalid input
- **THEN** the field retains focus, draft and visible feedback until correction or Escape cancellation

#### Scenario: Input isolation
- **WHEN** a field receives typing, Delete, Enter or Escape from focus acquisition through dismissal
- **THEN** only that field consumes the input, no canvas, tree or global shortcut fires and normal routing resumes afterward
