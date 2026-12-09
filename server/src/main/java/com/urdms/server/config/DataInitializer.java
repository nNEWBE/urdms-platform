package com.urdms.server.config;

import com.urdms.server.domain.*;
import com.urdms.server.ws.Hub;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;

/** Seeds a first admin account, an approved software catalog and a default blocklist. */
@Component
public class DataInitializer implements ApplicationRunner {
    private static final Logger log = LoggerFactory.getLogger(DataInitializer.class);
    private final UserAccountRepository users;
    private final CatalogItemRepository catalog;
    private final BlockedAppRepository blocked;
    private final PasswordEncoder encoder;
    private final Hub hub;

    public DataInitializer(UserAccountRepository users, CatalogItemRepository catalog,
                           BlockedAppRepository blocked, PasswordEncoder encoder, Hub hub) {
        this.users = users; this.catalog = catalog; this.blocked = blocked;
        this.encoder = encoder; this.hub = hub;
    }

    @Override
    public void run(ApplicationArguments args) {
        if (users.count() == 0) {
            UserAccount u = new UserAccount();
            u.username = "admin";
            u.passwordHash = encoder.encode(System.getenv().getOrDefault("URDMS_ADMIN_PASSWORD", "admin123"));
            u.role = Role.ADMIN;
            users.save(u);
            log.warn("Created default admin account 'admin'. CHANGE THE PASSWORD after first login.");
        }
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
