using System;
using System.Text;

namespace EsroRecord
{
    /// <summary>
    /// Finds the readable strings a payload carries: a u16 length followed by that many printable
    /// ASCII bytes, which is how this protocol writes every name it sends.
    /// </summary>
    static class Strings
    {
        public static string In(byte[] payload)
        {
            if (payload == null || payload.Length < 3) return "";
            var found = new StringBuilder();
            for (int i = 0; i + 2 < payload.Length; i++)
            {
                int len = payload[i] | (payload[i + 1] << 8);
                if (len < 2 || len > 40 || i + 2 + len > payload.Length) continue;
                bool printable = true;
                for (int k = 0; k < len; k++)
                {
                    byte c = payload[i + 2 + k];
                    if (c < 32 || c > 126) { printable = false; break; }
                }
                if (!printable) continue;
                var s = Encoding.ASCII.GetString(payload, i + 2, len);
                if (found.Length > 0) found.Append(", ");
                found.Append('"').Append(s).Append('"');
                i += 1 + len;
            }
            return found.Length > 0 ? "  strings: " + found : "";
        }
    }
}
