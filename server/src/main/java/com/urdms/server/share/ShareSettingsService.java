package com.urdms.server.share;

import jakarta.persistence.EntityManager;
import jakarta.persistence.PersistenceContext;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
public class ShareSettingsService {
    @PersistenceContext EntityManager em;
    private volatile ShSettings cache;

    @Transactional
    public ShSettings get() {
        ShSettings s = cache;
        if (s != null) return s;
        s = em.find(ShSettings.class, 1L);
        if (s == null) { s = new ShSettings(); em.persist(s); em.flush(); }
        em.detach(s);
        return cache = s;
    }

    @Transactional
    public ShSettings update(ShSettings in) {
        ShSettings s = em.find(ShSettings.class, 1L);
        if (s == null) { s = new ShSettings(); em.persist(s); }
        s.enabled = in.enabled; s.relayEnabled = in.relayEnabled; s.linksEnabled = in.linksEnabled;
        s.maxFileMb = Math.max(1, Math.min(in.maxFileMb, 20_000));
        s.quotaMb = Math.max(1, Math.min(in.quotaMb, 200_000));
        s.defaultExpiryHours = Math.max(1, in.defaultExpiryHours);
        s.maxExpiryHours = Math.max(s.defaultExpiryHours, in.maxExpiryHours);
        em.flush();
        em.detach(s);
        return cache = s;
    }
}
