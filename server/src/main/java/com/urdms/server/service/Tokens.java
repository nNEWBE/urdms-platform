package com.urdms.server.service;

import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Base64;
import java.util.HexFormat;

public final class Tokens {
    private static final SecureRandom RNG = new SecureRandom();
    private static final String PBKDF2_PREFIX = "urdms-pbkdf2";
    private static final int PBKDF2_ITERATIONS = 100_000;
    private static final int PBKDF2_KEY_BITS = 256;

    private Tokens() {}

    /** 256-bit random, URL-safe. */
    public static String newDeviceToken() {
        byte[] b = new byte[32];
        RNG.nextBytes(b);
        return Base64.getUrlEncoder().withoutPadding().encodeToString(b);
    }

    public static String newPairingCode() {
        return String.format("%06d", RNG.nextInt(1_000_000));
    }

    /** Timing-safe string comparison for secrets. */
    public static boolean constantEquals(String a, String b) {
        if (a == null || b == null) return false;
        return MessageDigest.isEqual(a.getBytes(StandardCharsets.UTF_8), b.getBytes(StandardCharsets.UTF_8));
    }

    public static String sha256(String s) {
        return sha256Bytes(s.getBytes(StandardCharsets.UTF_8));
    }

    public static String sha256Bytes(byte[] b) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(b));
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    /** Hashes a per-PC uninstall password with PBKDF2-HMAC-SHA256 so both server and agent verify with stdlib JDK. */
    public static String hashUninstallPassword(String raw) {
        if (raw == null || raw.isEmpty()) throw new IllegalArgumentException("Password is empty");
        byte[] salt = new byte[16];
        RNG.nextBytes(salt);
        byte[] dk = pbkdf2(raw.toCharArray(), salt, PBKDF2_ITERATIONS, PBKDF2_KEY_BITS);
        Base64.Encoder enc = Base64.getEncoder();
        return PBKDF2_PREFIX + "$" + PBKDF2_ITERATIONS + "$" + enc.encodeToString(salt) + "$" + enc.encodeToString(dk);
    }

    public static boolean verifyUninstallPassword(String raw, String stored) {
        if (raw == null || stored == null || stored.isBlank()) return false;
        String[] parts = stored.split("\\$");
        if (parts.length != 4 || !PBKDF2_PREFIX.equals(parts[0])) return false;
        try {
            int iters = Integer.parseInt(parts[1]);
            if (iters < 10_000 || iters > 2_000_000) return false;
            Base64.Decoder dec = Base64.getDecoder();
            byte[] salt = dec.decode(parts[2]);
            byte[] expected = dec.decode(parts[3]);
            byte[] actual = pbkdf2(raw.toCharArray(), salt, iters, expected.length * 8);
            return MessageDigest.isEqual(actual, expected);
        } catch (Exception e) {
            return false;
        }
    }

    private static byte[] pbkdf2(char[] password, byte[] salt, int iterations, int keyBits) {
        try {
            PBEKeySpec spec = new PBEKeySpec(password, salt, iterations, keyBits);
            try {
                return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded();
            } finally {
                spec.clearPassword();
            }
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }
}
