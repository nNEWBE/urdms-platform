package com.urdms.agent;

import java.nio.file.Files;

/**
 * An administrator removed this device in the console: forget the pairing right away, on this PC, with no
 * password (the server is the authority). The server must confirm it, so a forged close frame cannot do it.
 */
final class RevokedUnpair {
    private RevokedUnpair() {}

    static boolean run(AgentConfig cfg) {
        try {
            if (!WatchdogService.serverSaysRevoked(cfg)) {
                // Could be a server restore or a network fault, not a removal: leave things as they are.
                Log.warn("Server closed the link as revoked but did not confirm - keeping the pairing");
                return false;
            }
            Log.info("Device removed by an administrator - unpairing");
            // This user's logon entry lives in their own registry hive, which the SYSTEM watchdog below cannot see.
            try { Autostart.apply(false); } catch (Throwable ignored) { }
            String r = WatchdogService.sendControl("REVOKED_UNPAIR", null); // SYSTEM watchdog, when protection is on
            if (r != null && r.startsWith("OK")) return true; // it stops this process
            AgentState.clear();
            try { Autostart.apply(false); } catch (Throwable ignored) { }
            try { AppLockGuard.restoreAllForUninstall(); } catch (Throwable ignored) { }
            Files.deleteIfExists(AgentConfig.file());
            try { TamperGuard.clearForUninstall(); } catch (Throwable ignored) { }
            Thread.sleep(500);
        } catch (Exception e) {
            Log.error("Unpair after removal failed", e);
        }
        System.exit(0);
        return true;
    }
}
