package com.urdms.server.config;

import jakarta.annotation.PreDestroy;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.context.event.ApplicationReadyEvent;
import org.springframework.context.event.EventListener;
import org.springframework.stereotype.Component;

import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.net.InterfaceAddress;
import java.net.NetworkInterface;
import java.nio.charset.StandardCharsets;
import java.util.Collections;

/**
 * Tells every PC and console on the LAN where this server is, without anyone typing an address.
 *
 * mDNS ({@link MdnsAdvertiser}) is blocked by some switches and by Android power saving, and Dart has no
 * built-in resolver, so the server also sends a plain UDP broadcast ("URDMS1|port|name") on every
 * interface every two seconds. Agents and consoles listen on {@link #PORT}.
 */
@Component
public class LanBeacon {
    private static final Logger log = LoggerFactory.getLogger(LanBeacon.class);
    public static final int PORT = 47808;

    private final boolean enabled;
    private final int port;
    private final String name;
    private volatile boolean running;
    private volatile DatagramSocket socket;

    public LanBeacon(@Value("${urdms.beacon:true}") boolean enabled,
                     @Value("${server.port:8080}") int port,
                     @Value("${urdms.server-name:}") String name) {
        this.enabled = enabled;
        this.port = port;
        this.name = name == null || name.isBlank() ? hostName() : name.trim();
    }

    private static String hostName() {
        try { return InetAddress.getLocalHost().getHostName(); } catch (Exception e) { return "URDMS Server"; }
    }

    @EventListener(ApplicationReadyEvent.class)
    public void start() {
        if (!enabled) return;
        running = true;
        Thread.ofPlatform().daemon().name("urdms-beacon").start(() -> {
            try (DatagramSocket s = new DatagramSocket()) {
                s.setBroadcast(true);
                socket = s;
                byte[] msg = ("URDMS1|" + port + "|" + name.replace('|', ' ')).getBytes(StandardCharsets.UTF_8);
                log.info("LAN beacon: announcing port {} on UDP {}", port, PORT);
                while (running) {
                    for (NetworkInterface ni : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                        try {
                            if (!ni.isUp() || ni.isLoopback()) continue;
                            for (InterfaceAddress ia : ni.getInterfaceAddresses()) {
                                InetAddress b = ia.getBroadcast();
                                if (b == null) continue;
                                s.send(new DatagramPacket(msg, msg.length, b, PORT));
                            }
                        } catch (Exception ignored) {
                            // one bad adapter (VPN, disabled NIC) must not stop the others
                        }
                    }
                    Thread.sleep(2000);
                }
            } catch (InterruptedException ignored) {
            } catch (Exception e) {
                log.warn("LAN beacon disabled: {}", e.getMessage());
            }
        });
    }

    @PreDestroy
    public void stop() {
        running = false;
        DatagramSocket s = socket;
        if (s != null) s.close();
    }
}
