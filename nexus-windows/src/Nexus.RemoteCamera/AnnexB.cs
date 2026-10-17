namespace Nexus.RemoteCamera;

public static class AnnexB
{
    public static List<byte[]> Units(byte[] payload)
    {
        var marks = new List<(int Code, int Payload)>();
        var index = 0;
        while (index + 2 < payload.Length)
        {
            if (index + 3 < payload.Length
                && payload[index] == 0
                && payload[index + 1] == 0
                && payload[index + 2] == 0
                && payload[index + 3] == 1)
            {
                marks.Add((index, index + 4));
                index += 4;
            }
            else if (payload[index] == 0 && payload[index + 1] == 0 && payload[index + 2] == 1)
            {
                marks.Add((index, index + 3));
                index += 3;
            }
            else
            {
                index += 1;
            }
        }

        var units = new List<byte[]>(marks.Count);
        for (var offset = 0; offset < marks.Count; offset++)
        {
            var mark = marks[offset];
            var end = offset + 1 < marks.Count ? marks[offset + 1].Code : payload.Length;
            if (end > mark.Payload)
            {
                units.Add(payload[mark.Payload..end]);
            }
        }

        return units;
    }

    public static byte Kind(byte[] unit) => unit.Length == 0 ? (byte)0 : (byte)(unit[0] & 0x1f);
}
