package com.urdms.server.config;

import jakarta.annotation.PreDestroy;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.context.event.ApplicationReadyEvent;
import org.springframework.context.event.EventListener;
import org.springframework.stereotype.Component;

import javax.jmdns.JmDNS;
import javax.jmdns.ServiceInfo;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.Collections;

/** Announces "_urdms._tcp.local." so agents on the LAN can find the server without typing an IP. */
@Component
public class MdnsAdvertiser {
    private static final Logger log = LoggerFactory.getLogger(MdnsAdvertiser.class);
    private final boolean enabled;
    private final int port;
    private volatile JmDNS jmdns;

    public MdnsAdvertiser(@Value("${urdms.mdns:true}") boolean enabled, @Value("${server.port:8080}") int port) {
        this.enabled = enabled;
        this.port = port;
    }

    @EventListener(ApplicationReadyEvent.class)
    public void start() {
        if (!enabled) return;
        Thread.ofVirtual().start(() -> {
            try {
                InetAddress addr = lanAddress();
                jmdns = JmDNS.create(addr, "urdms-server");
                jmdns.registerService(ServiceInfo.create("_urdms._tcp.local.", "URDMS Server", port, "path=/"));
                log.info("mDNS: advertising _urdms._tcp on {}:{}", addr.getHostAddress(), port);
            } catch (Exception e) {
                log.warn("mDNS advertising disabled: {}", e.getMessage());
            }
        });
    }

    /** Best-effort pick of a site-local IPv4 address on a physical, up interface. */
    public static InetAddress lanAddress() throws Exception {
        for (NetworkInterface ni : Collections.list(NetworkInterface.getNetworkInterfaces())) {
            if (!ni.isUp() || ni.isLoopback() || ni.isVirtual()) continue;
            String n = (ni.getDisplayName() + ni.getName()).toLowerCase();
            if (n.contains("vmware") || n.contains("virtualbox") || n.contains("hyper-v")
                    || n.contains("wsl") || n.contains("docker") || n.contains("vethernet")) continue;
            for (InetAddress a : Collections.list(ni.getInetAddresses())) {
                if (a instanceof Inet4Address && a.isSiteLocalAddress()) return a;
            }
        }
        return InetAddress.getLocalHost();
    }

    @PreDestroy
    public void stop() {
        try { if (jmdns != null) jmdns.close(); } catch (Exception ignored) { }
    }
}
