package com.urdms.server;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.AuditEntryRepository;
import com.urdms.server.domain.DeviceActivityLogRepository;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.domain.MonitoringPolicyRepository;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.MediaType;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT)
@AutoConfigureMockMvc
@TestPropertySource(properties = {
        "spring.datasource.url=jdbc:h2:mem:urdms_test;DB_CLOSE_DELAY=-1",
        "urdms.mdns=false"
})
class MobileMonitoringTests {

    @Autowired MockMvc mvc;
    @Autowired ObjectMapper json;
    @Autowired DeviceRepository devices;
    @Autowired DeviceActivityLogRepository activityLogs;
    @Autowired MonitoringPolicyRepository policies;
    @Autowired AuditEntryRepository auditRepo;

    private String loginAdmin() throws Exception {
        MvcResult r = mvc.perform(post("/api/auth/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"username\":\"admin\",\"password\":\"admin123\"}"))
                .andExpect(status().isOk())
                .andReturn();
        return json.readTree(r.getResponse().getContentAsString()).get("token").asText();
    }

    @Test
    void mobileTelemetryAndActivityLogsWorkWithoutScreenCapture() throws Exception {
        String jwt = loginAdmin();

        // 1. Create pairing code and pair an Android device
        MvcResult codeRes = mvc.perform(post("/api/pairing-codes")
                        .header("Authorization", "Bearer " + jwt)
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"lab\":\"Mobile Lab\"}"))
                .andExpect(status().isOk())
                .andReturn();
        String code = json.readTree(codeRes.getResponse().getContentAsString()).get("code").asText();

        MvcResult pairRes = mvc.perform(post("/api/agents/pair")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"code\":\"" + code + "\",\"hostname\":\"Pixel 9 Pro\",\"platform\":\"android\"}"))
                .andExpect(status().isOk())
                .andReturn();
        JsonNode paired = json.readTree(pairRes.getResponse().getContentAsString());
        long deviceId = paired.get("deviceId").asLong();
        String deviceToken = paired.get("token").asText();

        // 2. Reject unauthenticated telemetry ingest
        mvc.perform(post("/api/agents/telemetry")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"heartbeat\":{}}"))
                .andExpect(status().isUnauthorized());

        // 3. Ingest compliant operational telemetry + activity logs via official admin APIs (no thumbnail/screen capture)
        String payload = """
                {
                  "heartbeat": {
                    "ramUsed": 2147483648,
                    "ramTotal": 8589934592,
                    "storageUsed": 16000000000,
                    "storageTotal": 64000000000,
                    "uptime": 3600,
                    "batteryLevel": 88,
                    "charging": true,
                    "chargeSource": "AC",
                    "batteryTempC": 30.5,
                    "thermalStatus": "NONE",
                    "screenInteractive": true,
                    "powerSaveMode": false,
                    "networkType": "WIFI",
                    "networkMetered": false,
                    "vpnActive": true,
                    "foregroundApp": "com.king.candycrushsaga",
                    "foregroundTitle": "Candy Crush · Battery 88%",
                    "managementMode": "DEVICE_OWNER",
                    "securityPatch": "2026-10-05",
                    "deviceEncrypted": true,
                    "screenLockEnforced": true,
                    "usageAccessGranted": true,
                    "securityLoggingActive": true,
                    "networkLoggingActive": false,
                    "telemetryMode": "OFFICIAL_ADMIN_NO_CAPTURE"
                  },
                  "events": [
                    {
                      "timestamp": "2026-12-09T01:30:00Z",
                      "category": "APP_USAGE",
                      "eventType": "APP_FOREGROUND",
                      "packageName": "com.king.candycrushsaga",
                      "appLabel": "Candy Crush",
                      "details": "Activity resumed via UsageStatsManager",
                      "sourceFramework": "UsageStatsManager"
                    },
                    {
                      "timestamp": "2026-12-09T01:30:05Z",
                      "category": "SECURITY",
                      "eventType": "KEYGUARD_SECURED",
                      "details": "Android SecurityLog tag=210006",
                      "sourceFramework": "DevicePolicyManager"
                    }
                  ]
                }
                """;

        mvc.perform(post("/api/agents/telemetry")
                        .header("X-Device-Token", deviceToken)
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(payload))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.ok").value(true))
                .andExpect(jsonPath("$.policy.type").value("monitoring_policy"));

        // 4. Verify device view reflects mobile telemetry & blocked app alert without any thumbnail
        mvc.perform(get("/api/devices/" + deviceId)
                        .header("Authorization", "Bearer " + jwt))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.platform").value("android"))
                .andExpect(jsonPath("$.batteryLevel").value(88))
                .andExpect(jsonPath("$.networkType").value("WIFI"))
                .andExpect(jsonPath("$.vpnActive").value(true))
                .andExpect(jsonPath("$.managementMode").value("DEVICE_OWNER"))
                .andExpect(jsonPath("$.telemetryMode").value("OFFICIAL_ADMIN_NO_CAPTURE"))
                .andExpect(jsonPath("$.deviceEncrypted").value(true))
                .andExpect(jsonPath("$.alert").value("Blocked app in use: Candy Crush"));

        mvc.perform(get("/api/devices/" + deviceId + "/thumbnail")
                        .header("Authorization", "Bearer " + jwt))
                .andExpect(status().isNotFound());

        // 5. Verify activity logs query & category filtering
        mvc.perform(get("/api/devices/" + deviceId + "/activity-logs")
                        .header("Authorization", "Bearer " + jwt))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2));

        mvc.perform(get("/api/devices/" + deviceId + "/activity-logs?category=SECURITY")
                        .header("Authorization", "Bearer " + jwt))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(1))
                .andExpect(jsonPath("$[0].eventType").value("KEYGUARD_SECURED"))
                .andExpect(jsonPath("$[0].sourceFramework").value("DevicePolicyManager"));

        // 6. Update enterprise monitoring policy & verify validation + persistence
        mvc.perform(put("/api/monitoring/policy")
                        .header("Authorization", "Bearer " + jwt)
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"privacyMode\":\"INVALID_MODE\"}"))
                .andExpect(status().isBadRequest());

        mvc.perform(put("/api/monitoring/policy")
                        .header("Authorization", "Bearer " + jwt)
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"privacyMode\":\"HASH_PACKAGES\",\"networkMetadataEnabled\":true,\"heartbeatIntervalSec\":15}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.privacyMode").value("HASH_PACKAGES"))
                .andExpect(jsonPath("$.networkMetadataEnabled").value(true))
                .andExpect(jsonPath("$.heartbeatIntervalSec").value(15));

        // 7. Purge logs and verify audit trail
        mvc.perform(delete("/api/devices/" + deviceId + "/activity-logs")
                        .header("Authorization", "Bearer " + jwt))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.deleted").value(2));

        assertThat(activityLogs.findByDeviceIdOrderByTimestampDesc(deviceId, org.springframework.data.domain.PageRequest.of(0, 10))).isEmpty();
        assertThat(auditRepo.findTop500ByOrderByIdDesc().stream().anyMatch(a -> "MOBILE_POLICY_UPDATED".equals(a.action))).isTrue();
        assertThat(auditRepo.findTop500ByOrderByIdDesc().stream().anyMatch(a -> "MOBILE_LOGS_PURGED".equals(a.action))).isTrue();
    }
}
