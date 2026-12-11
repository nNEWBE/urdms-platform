package com.urdms.server.web;

import com.urdms.server.domain.*;
import com.urdms.server.security.Current;
import com.urdms.server.service.AuditService;
import com.urdms.server.ws.Hub;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.util.*;

/**
 * Labs / rooms with a rows x seats grid, and placing PCs on seats. Reads are for staff; changes are admin only.
 * Devices keep the lab as a name (so pairing codes and older consoles keep working); renaming a lab renames it there.
 */
@RestController
@RequestMapping("/api/labs")
public class LabController {
    record LabReq(String name, Integer rows, Integer seats, Boolean force) {}
    record AssignReq(Long deviceId, Integer row, Integer col) {}

    private final LabRepository labs;
    private final DeviceRepository devices;
    private final PairingCodeRepository codes;
    private final Hub hub;
    private final AuditService audit;

    public LabController(LabRepository labs, DeviceRepository devices, PairingCodeRepository codes, Hub hub, AuditService audit) {
        this.labs = labs; this.devices = devices; this.codes = codes; this.hub = hub; this.audit = audit;
    }

    @GetMapping
    public List<Map<String, Object>> list() {
        List<Device> all = devices.findAll();
        return labs.findAll().stream().sorted(Comparator.comparing(l -> l.name.toLowerCase(Locale.ROOT)))
                .map(l -> view(l, all)).toList();
    }

    @PostMapping
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> create(@RequestBody LabReq r) {
        String name = cleanName(r.name());
        if (labs.findByNameIgnoreCase(name).isPresent()) throw new ResponseStatusException(HttpStatus.CONFLICT, "A lab with that name already exists");
        Lab l = new Lab();
        l.name = name;
        l.seatRows = dim(r.rows(), 4, "rows");
        l.seatsPerRow = dim(r.seats(), 6, "seats per row");
        labs.save(l);
        hub.labsChanged();
        audit.log(Current.name(), "LAB_CREATED", l.name, l.seatRows + "x" + l.seatsPerRow);
        return view(l, devices.findAll());
    }

    @PutMapping("/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    @Transactional
    public Map<String, Object> update(@PathVariable long id, @RequestBody LabReq r) {
        Lab l = find(id);
        String oldName = l.name;
        if (r.name() != null && !r.name().isBlank()) {
            String name = cleanName(r.name());
            Optional<Lab> clash = labs.findByNameIgnoreCase(name);
            if (clash.isPresent() && !clash.get().id.equals(l.id)) throw new ResponseStatusException(HttpStatus.CONFLICT, "A lab with that name already exists");
            l.name = name;
        }
        int rows = r.rows() == null ? l.seatRows : dim(r.rows(), l.seatRows, "rows");
        int seats = r.seats() == null ? l.seatsPerRow : dim(r.seats(), l.seatsPerRow, "seats per row");

        List<Device> inLab = devices.findByLab(oldName);
        List<Device> outside = inLab.stream().filter(d -> d.seatRow != null && d.seatCol != null
                && (d.seatRow > rows || d.seatCol > seats)).toList();
        if (!outside.isEmpty() && !Boolean.TRUE.equals(r.force())) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, outside.size() + " PC(s) sit on seats that would no longer exist. "
                    + "Confirm to move them to the unseated list.");
        }
        l.seatRows = rows;
        l.seatsPerRow = seats;
        labs.save(l);
        Set<Long> touched = new HashSet<>();
        for (Device d : outside) { d.seatRow = null; d.seatCol = null; touched.add(d.id); }
        if (!l.name.equals(oldName)) {
            for (Device d : inLab) { d.lab = l.name; touched.add(d.id); }
            codes.findAll().stream().filter(c -> oldName.equals(c.lab)).forEach(c -> { c.lab = l.name; codes.save(c); });
        }
        devices.saveAll(inLab);
        inLab.stream().filter(d -> touched.contains(d.id)).forEach(hub::deviceChanged);
        hub.labsChanged();
        audit.log(Current.name(), "LAB_UPDATED", l.name, (oldName.equals(l.name) ? "" : "renamed from " + oldName + "; ") + rows + "x" + seats);
        return view(l, devices.findAll());
    }

    @DeleteMapping("/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    @Transactional
    public Map<String, String> delete(@PathVariable long id) {
        Lab l = find(id);
        List<Device> inLab = devices.findByLab(l.name);
        for (Device d : inLab) { d.lab = null; d.seatRow = null; d.seatCol = null; }
        devices.saveAll(inLab);
        labs.delete(l);
        inLab.forEach(hub::deviceChanged);
        hub.labsChanged();
        audit.log(Current.name(), "LAB_DELETED", l.name, inLab.size() + " PC(s) left unassigned");
        return Map.of("status", "ok");
    }

    /**
     * Places a PC: {@code row}/{@code col} given = that seat (the PC there, if any, swaps into this PC's old seat);
     * both null = take it off its seat but keep it in this lab.
     */
    @PostMapping("/{id}/assign")
    @PreAuthorize("hasRole('ADMIN')")
    @Transactional
    public Map<String, Object> assign(@PathVariable long id, @RequestBody AssignReq r) {
        Lab l = find(id);
        if (r.deviceId() == null) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "deviceId is required");
        Device d = devices.findById(r.deviceId()).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "No such device"));
        boolean seat = r.row() != null && r.col() != null;
        if (seat && (r.row() < 1 || r.row() > l.seatRows || r.col() < 1 || r.col() > l.seatsPerRow))
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "That seat is outside this lab's " + l.seatRows + " x " + l.seatsPerRow + " layout");

        List<Device> changed = new ArrayList<>();
        String fromLab = d.lab;
        Integer oldRow = d.seatRow, oldCol = d.seatCol;
        if (seat) {
            Device other = devices.findByLab(l.name).stream()
                    .filter(x -> !x.id.equals(d.id) && Objects.equals(x.seatRow, r.row()) && Objects.equals(x.seatCol, r.col()))
                    .findFirst().orElse(null);
            if (other != null) {
                // Swap into the old seat when it is in this same lab, otherwise the other PC becomes unseated.
                boolean sameLab = l.name.equals(fromLab) && oldRow != null && oldCol != null;
                other.seatRow = sameLab ? oldRow : null;
                other.seatCol = sameLab ? oldCol : null;
                changed.add(other);
            }
        }
        d.lab = l.name;
        d.seatRow = seat ? r.row() : null;
        d.seatCol = seat ? r.col() : null;
        changed.add(d);
        devices.saveAll(changed);
        changed.forEach(hub::deviceChanged);
        hub.labsChanged();
        audit.log(Current.name(), "SEAT_ASSIGNED", Hub.deviceLabel(d), l.name + (seat ? " R" + r.row() + "-S" + r.col() : " (unseated)"));
        return view(l, devices.findAll());
    }

    // ------------------------------------------------------------------ util

    /** Creates the lab if a device or pairing code names one that has no record yet. */
    public static void ensure(LabRepository labs, String name) {
        if (name == null || name.isBlank() || labs.findByNameIgnoreCase(name.trim()).isPresent()) return;
        Lab l = new Lab();
        l.name = name.trim();
        labs.save(l);
    }

    private Map<String, Object> view(Lab l, List<Device> all) {
        List<Device> in = all.stream().filter(d -> l.name.equalsIgnoreCase(d.lab)).toList();
        long seated = in.stream().filter(d -> d.seatRow != null && d.seatCol != null).count();
        long online = in.stream().filter(d -> hub.isOnline(d.id)).count();
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", l.id);
        m.put("name", l.name);
        m.put("rows", l.seatRows);
        m.put("seats", l.seatsPerRow);
        m.put("devices", in.size());
        m.put("seated", seated);
        m.put("online", online);
        return m;
    }

    private Lab find(long id) {
        return labs.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "No such lab"));
    }

    private static String cleanName(String n) {
        String s = n == null ? "" : n.trim();
        if (s.isEmpty()) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Lab name is required");
        return s.length() > 100 ? s.substring(0, 100) : s;
    }

    private static int dim(Integer v, int def, String what) {
        int n = v == null ? def : v;
        if (n < 1 || n > 30) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Number of " + what + " must be between 1 and 30");
        return n;
    }
}
