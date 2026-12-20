package com.urdms.agent;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

/**
 * Reads the target program of a Windows shortcut (.lnk) straight from the file ([MS-SHLLINK]: header, optional
 * item-ID list, then LinkInfo with the local base path). No COM and no PowerShell, so it is fast enough to run for
 * every Start-menu entry during an app scan. Returns null for shortcuts that point at no local file (Store apps,
 * URLs, advertised MSI shortcuts).
 */
final class ShellLinks {
    private ShellLinks() {}

    static String target(String lnk) {
        try {
            if (lnk == null) return null;
            Path p = Path.of(lnk);
            if (!Files.isRegularFile(p) || Files.size(p) > 1 << 20) return null;
            ByteBuffer b = ByteBuffer.wrap(Files.readAllBytes(p)).order(ByteOrder.LITTLE_ENDIAN);
            if (b.limit() < 76 || b.getInt(0) != 0x4C) return null;
            int flags = b.getInt(20);
            int pos = 76;
            if ((flags & 0x1) != 0) pos += 2 + (b.getShort(pos) & 0xFFFF); // LinkTargetIDList
            if ((flags & 0x2) == 0 || pos + 28 > b.limit()) return null;    // no LinkInfo
            int infoStart = pos;
            int headerSize = b.getInt(infoStart + 4);
            int infoFlags = b.getInt(infoStart + 8);
            if ((infoFlags & 0x1) == 0) return null; // not a local volume path
            String base = null;
            if (headerSize >= 0x24) {
                int uOff = b.getInt(infoStart + 28);
                if (uOff > 0) base = utf16z(b, infoStart + uOff);
            }
            if (base == null || base.isBlank()) {
                int off = b.getInt(infoStart + 16);
                base = ansiz(b, infoStart + off);
            }
            if (base == null || base.isBlank()) return null;
            String suffix = ansiz(b, infoStart + b.getInt(infoStart + 24)); // CommonPathSuffix
            String t = base + (suffix == null ? "" : suffix);
            return t.isBlank() ? null : t;
        } catch (Exception e) {
            return null;
        }
    }

    private static String ansiz(ByteBuffer b, int at) {
        if (at <= 0 || at >= b.limit()) return null;
        int end = at;
        while (end < b.limit() && b.get(end) != 0) end++;
        byte[] s = new byte[end - at];
        b.get(at, s);
        return new String(s, Charset.defaultCharset());
    }

    private static String utf16z(ByteBuffer b, int at) {
        if (at <= 0 || at >= b.limit()) return null;
        int end = at;
        while (end + 1 < b.limit() && (b.get(end) != 0 || b.get(end + 1) != 0)) end += 2;
        byte[] s = new byte[end - at];
        b.get(at, s);
        return new String(s, StandardCharsets.UTF_16LE);
    }
}
