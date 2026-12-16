package com.urdms.server.ws;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.security.JwtService;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.Tokens;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.config.annotation.EnableWebSocket;
import org.springframework.web.socket.config.annotation.WebSocketConfigurer;
import org.springframework.web.socket.config.annotation.WebSocketHandlerRegistry;
import org.springframework.web.socket.handler.TextWebSocketHandler;
import org.springframework.web.socket.server.standard.ServletServerContainerFactoryBean;
import org.springframework.web.util.UriComponentsBuilder;

import java.net.InetSocketAddress;

@Configuration
@EnableWebSocket
public class WsConfig implements WebSocketConfigurer {
    private static final Logger log = LoggerFactory.getLogger(WsConfig.class);
    private final Hub hub;
    private final JwtService jwt;
    private final DeviceRepository devices;
    private final ObjectMapper json;
    private final com.urdms.server.service.RejectedAgents rejected;

    public WsConfig(Hub hub, JwtService jwt, DeviceRepository devices, ObjectMapper json,
                    com.urdms.server.service.RejectedAgents rejected) {
        this.hub = hub; this.jwt = jwt; this.devices = devices; this.json = json; this.rejected = rejected;
    }

    @Override
    public void registerWebSocketHandlers(WebSocketHandlerRegistry r) {
        r.addHandler(new AgentHandler(), "/ws/agent").setAllowedOriginPatterns("*");
        r.addHandler(new ConsoleHandler(), "/ws/console").setAllowedOriginPatterns("*");
    }

    /** Large enough for base64 thumbnails, SDP blobs and screen-broadcast frames. */
    @Bean
    public ServletServerContainerFactoryBean createWebSocketContainer() {
        ServletServerContainerFactoryBean c = new ServletServerContainerFactoryBean();
        c.setMaxTextMessageBufferSize(2 * 1024 * 1024);
        c.setMaxBinaryMessageBufferSize(4 * 1024 * 1024); // screen broadcast JPEG frames
        c.setMaxSessionIdleTimeout(120_000L);
        return c;
    }

    private static String query(WebSocketSession s, String name) {
        return s.getUri() == null ? null
                : UriComponentsBuilder.fromUri(s.getUri()).build().getQueryParams().getFirst(name);
    }

    private static String ip(WebSocketSession s) {
        InetSocketAddress a = s.getRemoteAddress();
        return a == null ? null : a.getAddress().getHostAddress();
    }

    class AgentHandler extends TextWebSocketHandler {
        @Override
        public void afterConnectionEstablished(WebSocketSession s) throws Exception {
            String token = query(s, "token");
            Device d = token == null ? null : devices.findByTokenHash(Tokens.sha256(token)).orElse(null);
            if (d == null) {
                String real = s.getHandshakeHeaders().getFirst("X-Forwarded-For");
                String from = real != null && !real.isBlank() ? real.split(",")[0].trim() : ip(s);
                rejected.record(token, from);
                log.warn("Rejected agent connection from {} (bad token)", from);
                s.close(CloseStatus.POLICY_VIOLATION.withReason("invalid device token"));
                return;
            }
            s.getAttributes().put("deviceId", d.id);
            hub.agentConnected(d.id, s, ip(s));
        }

        @Override
        protected void handleTextMessage(WebSocketSession s, TextMessage msg) {
            Long id = (Long) s.getAttributes().get("deviceId");
            if (id == null) return;
            try {
                JsonNode m = json.readTree(msg.getPayload());
                hub.agentMessage(id, m);
            } catch (Exception e) {
                log.warn("Bad agent message from {}: {}", id, e.getMessage());
            }
        }

        @Override
        public void afterConnectionClosed(WebSocketSession s, CloseStatus status) {
            Long id = (Long) s.getAttributes().get("deviceId");
            if (id != null) hub.agentDisconnected(id, s);
        }
    }

    class ConsoleHandler extends TextWebSocketHandler {
        @Override
        public void afterConnectionEstablished(WebSocketSession s) throws Exception {
            UserPrincipal p = jwt.verify(query(s, "token"));
            if (p == null) {
                s.close(CloseStatus.POLICY_VIOLATION.withReason("invalid or expired login"));
                return;
            }
            s.getAttributes().put("user", p);
            hub.consoleConnected(s, p, "watch".equals(query(s, "thumbs")));
        }

        @Override
        protected void handleTextMessage(WebSocketSession s, TextMessage msg) {
            if (s.getAttributes().get("user") == null) return;
            try {
                hub.consoleMessage(s, json.readTree(msg.getPayload()));
            } catch (Exception e) {
                log.warn("Bad console message: {}", e.getMessage());
            }
        }

        @Override
        public void afterConnectionClosed(WebSocketSession s, CloseStatus status) {
            hub.consoleDisconnected(s);
        }
    }
}
