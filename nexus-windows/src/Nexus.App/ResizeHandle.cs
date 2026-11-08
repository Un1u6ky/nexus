using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Controls;

namespace Nexus.App;

/// A strip that shows the left-right resize pointer, for dragging a column wider or narrower.
public sealed partial class ResizeHandle : Grid
{
    public ResizeHandle()
    {
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
    }
}
