package com.urdms.server.config;

import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.context.annotation.Configuration;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** ICE (STUN/TURN) servers handed to both peers. Empty list = LAN-only direct connections. */
@Configuration
@ConfigurationProperties(prefix = "urdms")
public class IceProperties {
    private List<Map<String, Object>> iceServers = new ArrayList<>();

    public List<Map<String, Object>> getIceServers() { return iceServers; }

    public void setIceServers(List<Map<String, Object>> iceServers) { this.iceServers = iceServers; }
}
