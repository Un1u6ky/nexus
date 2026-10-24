namespace Nexus.SharedPointer;

public static class PointerDrag
{
    public static bool Offer(bool entered, bool buttonDown, IReadOnlyList<string> paths, Guid? neighbor, out Guid id)
    {
        id = default;
        if (!entered || !buttonDown || neighbor is not Guid chosen || paths.Count == 0)
        {
            return false;
        }

        id = chosen;
        return true;
    }
}
