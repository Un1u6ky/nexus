namespace Nexus.SharedPointer;

public static class PointerStatus
{
    public static string Text(string name, bool announced, bool heard)
    {
        if (heard)
        {
            return $"Move the pointer off the left or right edge. It appears on the opposite side of {name}. The far edge holds it there. Come back through the same edge.";
        }

        if (announced)
        {
            return $"{name} is on. Waiting for its screen size.";
        }

        return $"{name} has shared pointer turned off.";
    }
}
