---
name: appkit-window-layout
description: Diagnose and implement reliable initial sizing, Auto Layout, and two-dimensional resizing for AppKit windows.
---

# AppKit Window Layout

Use this skill when an AppKit window collapses, ignores its requested initial size, or resizes in only one dimension.

## Let vertical stacks follow the window width

An `NSStackView` containing an `NSScrollView` can collapse to only its edge insets when the scroll view has no useful intrinsic width and its width is derived from the enclosing stack. In one observed case, 24-point left and right insets produced a 48-point-wide window despite a larger initial `NSWindow` content size and minimum size.

For a vertical stack that should expand with its window, use `.width` alignment so arranged views follow the stack's available width. A `.leading`-aligned stack with manually constrained scroll-view width can settle at its minimum width; in the Journal Sync window this also prevented horizontal edge drags from changing the frame.

```swift
stack.alignment = .width
NSLayoutConstraint.activate([
    stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
    stack.trailingAnchor.constraint(equalTo: host.trailingAnchor),
    stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 680),
    content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
])
```

Set the stack's edge insets for padding rather than manually subtracting that padding from the scroll view width. Keep the document view tied to the scroll view's content width so its contents wrap to the visible area.

## Configure and verify the window

- Include `.resizable` in the window style mask.
- Set `contentMinSize` for content requirements and `minSize` for the outer frame; use `windowWillResize` as a user-resize guard when the app needs an explicit clamp.
- These minimums do not replace sound constraints. Auto Layout fitting can still leave the initial window at the minimum or collapse its content; verify the frame after the app has launched and laid out.
- Test the requested initial width separately from the minimum width. A lower-bound constraint can prevent a collapse while still causing the app to open at that lower bound rather than its desired initial size.
- Verify horizontal and vertical mouse-edge resizing independently. A working height drag does not prove width resizing works, and an Accessibility size setter is not a substitute for a real pointer drag.
