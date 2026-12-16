package com.urdms.server.config;

import com.urdms.server.domain.*;
import com.urdms.server.ws.Hub;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;

import java.util.Arrays;
import java.util.stream.Collectors;

/** Seeds a first admin account, an approved software catalog and a default blocklist. */
@Component
public class DataInitializer implements ApplicationRunner {
    private static final Logger log = LoggerFactory.getLogger(DataInitializer.class);
    private final UserAccountRepository users;
    private final CatalogItemRepository catalog;
    private final BlockedAppRepository blocked;
    private final PasswordEncoder encoder;
    private final Hub hub;
    private final LabRepository labs;
    private final DeviceRepository deviceRepo;
    private final JdbcTemplate jdbc;

    public DataInitializer(UserAccountRepository users, CatalogItemRepository catalog,
                           BlockedAppRepository blocked, PasswordEncoder encoder, Hub hub,
                           LabRepository labs, DeviceRepository deviceRepo, JdbcTemplate jdbc) {
        this.labs = labs; this.deviceRepo = deviceRepo;
        this.users = users; this.catalog = catalog; this.blocked = blocked;
        this.encoder = encoder; this.hub = hub; this.jdbc = jdbc;
    }

    /** Keeps Hibernate's enum check constraint synced with {@link Role} when new roles are added on upgraded DBs. */
    public void syncRoleConstraint() {
        // H2 databases made by Hibernate 6 store the role as a native ENUM of the roles that existed then, which
        // rejects new roles such as SUPER_ADMIN (the server would fail to start on upgrade). Widen it to VARCHAR;
        // the CHECK constraint below keeps the allowed values. One of these two statements fits H2, the other Postgres.
        for (String sql : new String[]{
                "ALTER TABLE admin_users ALTER COLUMN role SET DATA TYPE VARCHAR(32)",
                "ALTER TABLE admin_users ALTER COLUMN role TYPE VARCHAR(32) USING role::text"}) {
            try {
                if (roleColumnIsEnum()) jdbc.execute(sql);
            } catch (Exception e) {
                log.debug("Role column change skipped ({}): {}", sql, e.getMessage());
            }
        }
        try {
            String allowed = Arrays.stream(Role.values()).map(r -> "'" + r.name() + "'").collect(Collectors.joining(", "));
            jdbc.execute("ALTER TABLE admin_users DROP CONSTRAINT IF EXISTS admin_users_role_check");
            jdbc.execute("ALTER TABLE admin_users ADD CONSTRAINT admin_users_role_check CHECK (role IN (" + allowed + "))");
        } catch (Exception e) {
            log.debug("Skipping role constraint sync: {}", e.getMessage());
        }
    }

    /**
     * Upgrade path: installs from before SUPER_ADMIN existed have no super admin, and only a super admin can create
     * admins. Promote the seeded 'admin' account (or, if it was renamed or removed, the oldest ADMIN) so someone can.
     */
    public void promoteSuperAdmin() {
        java.util.List<UserAccount> all = users.findAll();
        if (all.stream().anyMatch(u -> u.role == Role.SUPER_ADMIN)) return;
        all.stream().filter(u -> u.role == Role.ADMIN)
                .min(java.util.Comparator.comparing((UserAccount u) -> !"admin".equalsIgnoreCase(u.username))
                        .thenComparing(u -> u.id))
                .ifPresent(u -> {
                    u.role = Role.SUPER_ADMIN;
                    users.save(u);
                    log.warn("Upgraded admin account '{}' to SUPER_ADMIN (only super admins can manage admin accounts).", u.username);
                });
    }

    private boolean roleColumnIsEnum() {
        try {
            String t = jdbc.queryForObject("SELECT DATA_TYPE FROM INFORMATION_SCHEMA.COLUMNS WHERE UPPER(TABLE_NAME) = 'ADMIN_USERS'"
                    + " AND UPPER(COLUMN_NAME) = 'ROLE'", String.class);
            return t != null && (t.toUpperCase().contains("ENUM") || t.equalsIgnoreCase("USER-DEFINED"));
        } catch (Exception e) {
            return false;
        }
    }

    /** Existing installs only had a lab name on each PC: give every such name a Lab sized to fit its seats. */
    private void seedLabs() {
        java.util.Map<String, int[]> need = new java.util.TreeMap<>();
        for (Device d : deviceRepo.findAll()) {
            if (d.lab == null || d.lab.isBlank()) continue;
            int[] n = need.computeIfAbsent(d.lab.trim(), k -> new int[]{4, 6});
            if (d.seatRow != null) n[0] = Math.max(n[0], d.seatRow);
            if (d.seatCol != null) n[1] = Math.max(n[1], d.seatCol);
        }
        need.forEach((name, n) -> {
            if (labs.findByNameIgnoreCase(name).isPresent()) return;
            Lab l = new Lab();
            l.name = name;
            l.seatRows = Math.min(n[0], 30);
            l.seatsPerRow = Math.min(n[1], 30);
            labs.save(l);
        });
    }

    @Override
    public void run(ApplicationArguments args) {
        syncRoleConstraint();
        if (users.count() == 0) {
            UserAccount u = new UserAccount();
            u.username = "admin";
            u.passwordHash = encoder.encode(System.getenv().getOrDefault("URDMS_ADMIN_PASSWORD", "admin123"));
            u.role = Role.SUPER_ADMIN;
            users.save(u);
            log.warn("Created default super admin account 'admin'. CHANGE THE PASSWORD after first login.");
        }
        promoteSuperAdmin();
        seedLabs();
        if (catalog.count() == 0) {
            String[][] items = {
                {"Visual Studio Code", "Microsoft.VisualStudioCode", "IDE"},
                {"IntelliJ IDEA Community", "JetBrains.IntelliJIDEA.Community", "IDE"},
                {"PyCharm Community", "JetBrains.PyCharm.Community", "IDE"},
                {"Eclipse Temurin JDK 21", "EclipseAdoptium.Temurin.21.JDK", "Compiler"},
                {"Python 3.12", "Python.Python.3.12", "Interpreter"},
                {"Node.js LTS", "OpenJS.NodeJS.LTS", "Runtime"},
                {"Git", "Git.Git", "Tool"},
                {"Notepad++", "Notepad++.Notepad++", "Editor"},
                {"Arduino IDE", "ArduinoSA.IDE.stable", "IDE"},
                {"Android Studio", "Google.AndroidStudio", "IDE"},
                {"7-Zip", "7zip.7zip", "Utility"},
            };
            for (String[] i : items) {
                CatalogItem c = new CatalogItem();
                c.name = i[0]; c.wingetId = i[1]; c.category = i[2];
                catalog.save(c);
            }
        }
        if (blocked.count() == 0) {
            String[][] items = {
                {"candycrush", "Candy Crush"}, {"steam", "Steam"}, {"epicgameslauncher", "Epic Games"},
                {"minecraft", "Minecraft"}, {"valorant", "Valorant"}, {"robloxplayer", "Roblox"},
                {"solitaire", "Solitaire"},
            };
            for (String[] i : items) {
                BlockedApp b = new BlockedApp();
                b.pattern = i[0]; b.label = i[1];
                blocked.save(b);
            }
            hub.refreshBlocklist();
        }
    }
}
