package com.urdms.agent;

import java.time.LocalTime;
import java.time.format.DateTimeFormatter;

/** Minimal console logger (the agent is normally started without a console; output goes to agent.log via the launcher). */
public final class Log {
    private static final DateTimeFormatter F = DateTimeFormatter.ofPattern("HH:mm:ss");

    private Log() {}

    public static void info(String m) { System.out.println(LocalTime.now().format(F) + " INFO  " + m); }

    public static void warn(String m) { System.out.println(LocalTime.now().format(F) + " WARN  " + m); }

    public static void error(String m, Throwable t) {
        System.out.println(LocalTime.now().format(F) + " ERROR " + m + (t == null ? "" : ": " + t));
        if (t != null && Boolean.getBoolean("urdms.debug")) t.printStackTrace(System.out);
    }
}
