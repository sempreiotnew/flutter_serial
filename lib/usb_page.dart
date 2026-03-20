// firemesh_page.dart  —  no main() here, drop into lib/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:usb_serial/usb_serial.dart';
import 'dart:typed_data';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

// ═══════════════════════════════════════════════════════════════
//  THEME
// ═══════════════════════════════════════════════════════════════
class C {
  static const bg    = Color(0xFF06080F);
  static const surf  = Color(0xFF090C18);
  static const card  = Color(0xFF0D1020);
  static const card2 = Color(0xFF111428);
  static const line  = Color(0xFF1A1F33);
  static const lineH = Color(0xFF242C44);
  static const t1    = Color(0xFFE0E4F2);
  static const t2    = Color(0xFF48526C);
  static const t3    = Color(0xFF222840);
  static const lbl   = Color(0xFF5E6884);
  static const fire  = Color(0xFFFF3B20);
  static const fireD = Color(0xFF380C08);
  static const green = Color(0xFF00D26A);
  static const blue  = Color(0xFF1A6EFF);
  static const amber = Color(0xFFFFAC00);
  static const purple= Color(0xFF9A5EE8);
  static const cyan  = Color(0xFF00BED4);
  static const List<Color> pal = [
    Color(0xFF1A6EFF), Color(0xFF00D26A), Color(0xFFFFAC00),
    Color(0xFF00BED4), Color(0xFFFF6B35), Color(0xFFFF2870), Color(0xFF35FFB8),
  ];
  static Color nodeClr(int i) => pal[i % pal.length];
}

// ═══════════════════════════════════════════════════════════════
//  MAC UTILS
// ═══════════════════════════════════════════════════════════════
String canonMac(String raw) {
  final hex = raw.trim().toUpperCase().replaceAll(':', '').replaceAll('-', '');
  if (hex.length != 12) return raw.trim().toUpperCase();
  final b = StringBuffer();
  for (int i = 0; i < 12; i += 2) {
    if (i > 0) b.write(':');
    b.write(hex.substring(i, i + 2));
  }
  return b.toString();
}

// Special routing MACs — not real nodes
const kRoot     = '00:00:00:00:00:00'; // "send to root"
const kBroadcast= '99:99:99:99:99:99'; // "root sends to all"
const kFF       = 'FF:FF:FF:FF:FF:FF'; // ethernet broadcast

bool isRoutingMac(String mac) =>
    mac == kRoot || mac == kBroadcast || mac == kFF;

String macLabel(String mac) {
  if (mac == kRoot)      return 'ROOT';
  if (mac == kBroadcast) return 'ALL';
  final hex = mac.replaceAll(':', '');
  return hex.length >= 4 ? hex.substring(hex.length - 4) : hex;
}

// ═══════════════════════════════════════════════════════════════
//  MESSAGE TYPE
// ═══════════════════════════════════════════════════════════════
enum MsgType { alarm, fwd, ack, discovery, info, unknown }

extension MsgTypeX on MsgType {
  String get label {
    switch (this) {
      case MsgType.alarm:     return 'ALARM';
      case MsgType.fwd:       return 'FWD';
      case MsgType.ack:       return 'ACK';
      case MsgType.discovery: return 'DISC';
      case MsgType.info:      return 'INFO';
      case MsgType.unknown:   return 'DATA';
    }
  }
  Color get color {
    switch (this) {
      case MsgType.alarm:     return C.fire;
      case MsgType.fwd:       return C.purple;
      case MsgType.ack:       return C.green;
      case MsgType.discovery: return C.cyan;
      case MsgType.info:      return C.amber;
      case MsgType.unknown:   return C.t2;
    }
  }
}

MsgType _typeOf(String raw) {
  switch (raw.trim()) {
    case '1': return MsgType.discovery;
    case '2': return MsgType.alarm;
    case '3': return MsgType.fwd;
    case '4': return MsgType.ack;
    case '5': return MsgType.info;
    default:  return MsgType.unknown;
  }
}

// ═══════════════════════════════════════════════════════════════
//  PACKET  (wire: src;dest;origin;rssi;msg_id;ttl;type;fwd;is_root;json)
// ═══════════════════════════════════════════════════════════════
class Pkt {
  final DateTime at;
  final String   src, dest, origin;
  final int      rssi, msgId, ttl;
  final MsgType  type;
  final bool     forwarded, isRoot;
  final String   rawJson;
  // Parsed JSON fields
  final String?  jsonOriginMac;   // origin_mac inside JSON
  final String?  alarmName;
  final int?     alarmEventId;
  final bool?    alarmActive;
  final List<_PeerEntry> infoPeers; // from INFO JSON

  Pkt({
    required this.at, required this.src, required this.dest,
    required this.origin, required this.rssi, required this.msgId,
    required this.ttl, required this.type, required this.forwarded,
    required this.isRoot, required this.rawJson,
    this.jsonOriginMac, this.alarmName, this.alarmEventId,
    this.alarmActive, this.infoPeers = const [],
  });

  // Who actually created this message (JSON origin_mac takes priority)
  String get trueOrigin => jsonOriginMac ?? origin;

  // Is this a forwarded copy of another node's message?
  bool get isRelay => src != trueOrigin;

  String get timeStr {
    final h = at.hour.toString().padLeft(2, '0');
    final m = at.minute.toString().padLeft(2, '0');
    final s = at.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }
}

class _PeerEntry {
  final String mac;
  final int    rssi;
  final bool   active;
  _PeerEntry(this.mac, this.rssi, this.active);
}

Pkt? parsePkt(String line) {
  final parts = line.split(';');
  if (parts.length < 8) return null;

  final src     = canonMac(parts[0]);
  final dest    = canonMac(parts[1]);
  final origin  = canonMac(parts[2]);
  final rssi    = int.tryParse(parts[3].trim()) ?? 0;
  final msgId   = int.tryParse(parts[4].trim()) ?? 0;
  final ttl     = int.tryParse(parts[5].trim()) ?? 0;
  final typeRaw = parts[6].trim();
  var   isRoot  = parts[7].trim().toLowerCase() == 'true';
  final fwd     = parts.length > 8 ? parts[8].trim().toLowerCase() == 'true' : false;
  final rawJson = parts.length > 9 ? parts.sublist(9).join(';').trim() : '';
  final type    = _typeOf(typeRaw);

  String? jsonOriginMac;
  String? alarmName;
  int?    alarmEventId;
  bool?   alarmActive;
  final   infoPeers = <_PeerEntry>[];

  if (rawJson.isNotEmpty) {
    try {
      final j = jsonDecode(rawJson) as Map<String, dynamic>;

      // origin_mac inside JSON is always the true creator
      if (j['origin_mac'] != null) {
        jsonOriginMac = canonMac(j['origin_mac'].toString());
      }

      // is_root can be in JSON too — firmware sets it there
      if (j['is_root'] == true) isRoot = true;

      if (type == MsgType.alarm) {
        alarmName     = j['name']?.toString() ?? '';
        alarmEventId  = j['event_id'] as int? ?? 0;
        alarmActive   = j['alarm'] == true;
      }

      if (type == MsgType.info) {
        final peers = j['peers'] as List? ?? [];
        for (final p in peers) {
          final pm = p as Map<String, dynamic>;
          final mac = canonMac(pm['mac']?.toString() ?? '');
          if (!isRoutingMac(mac)) {
            infoPeers.add(_PeerEntry(
              mac,
              pm['rssi'] as int? ?? 0,
              pm['active'] == true,
            ));
          }
        }
      }
    } catch (_) {}
  }

  return Pkt(
    at: DateTime.now(), src: src, dest: dest, origin: origin,
    rssi: rssi, msgId: msgId, ttl: ttl, type: type,
    forwarded: fwd, isRoot: isRoot, rawJson: rawJson,
    jsonOriginMac: jsonOriginMac, alarmName: alarmName,
    alarmEventId: alarmEventId, alarmActive: alarmActive,
    infoPeers: infoPeers,
  );
}

// ═══════════════════════════════════════════════════════════════
//  MESH NODE
// ═══════════════════════════════════════════════════════════════
class MeshNode {
  final String mac;
  final Color  color;
  int      pktCount = 0;
  int      rssi     = 0;
  bool     isRoot   = false;
  DateTime lastSeen = DateTime.now();
  // mac → {rssi, active}  from latest INFO from this node
  final Map<String, _PeerEntry> peers = {};
  // Alarm names currently firing from this node
  Set<String> alarmNames = {};

  MeshNode(this.mac, this.color);

  String get label    => macLabel(mac);
  bool   get alive    => DateTime.now().difference(lastSeen).inSeconds < 60;
  bool   get hasAlarm => alarmNames.isNotEmpty;
}

// ═══════════════════════════════════════════════════════════════
//  ACTIVE ALARM
// ═══════════════════════════════════════════════════════════════
class ActiveAlarm {
  final String originMac, name;
  int directPkts = 0, relayPkts = 0, lastEvtId = 0;
  DateTime lastAt = DateTime.now();
  ActiveAlarm(this.originMac, this.name);
  String get id    => '$originMac|$name';
  int    get total => directPkts + relayPkts;
  void absorb(Pkt p) {
    if (p.isRelay) relayPkts++; else directPkts++;
    lastEvtId = p.alarmEventId ?? lastEvtId;
    lastAt    = p.at;
  }
}

// ═══════════════════════════════════════════════════════════════
//  FLASH  — dot travelling src→dest on topology canvas
// ═══════════════════════════════════════════════════════════════
enum FlashKind { alarm, relay, info, normal }

class Flash {
  final String    from, to;
  final FlashKind kind;
  final DateTime  born;
  static const kMs = 900;
  Flash(this.from, this.to, this.kind) : born = DateTime.now();
  double? t(DateTime now) {
    final ms = now.difference(born).inMilliseconds;
    if (ms > kMs) return null;
    return ms / kMs;
  }
  Color color(Color nodeColor) {
    switch (kind) {
      case FlashKind.alarm:  return C.fire;
      case FlashKind.relay:  return C.purple;
      case FlashKind.info:   return C.amber;
      case FlashKind.normal: return nodeColor;
    }
  }
}

// ═══════════════════════════════════════════════════════════════
//  MESH STATE
// ═══════════════════════════════════════════════════════════════
class MeshState extends ChangeNotifier {
  UsbPort?                      _port;
  StreamSubscription<UsbEvent>? _usbEvt;
  String _buf = '';
  bool   connected = false;
  String? usbLabel;

  final packets = <Pkt>[];
  final nodes   = <String, MeshNode>{}; // real device MACs only
  final alarms  = <String, ActiveAlarm>{};
  final flashes = <Flash>[];

  int _palIdx = 0, _geralSeq = 0;
  bool get hasAlarms => alarms.isNotEmpty;
  int  get geralSeq  => _geralSeq;

  // The root node MAC (first isRoot=true sender we see, or null)
  String? rootMac;

  MeshState() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initUsb(); _watchPlug();
    });
  }

  // ── USB ──────────────────────────────────────────────────────
  Future<void> _initUsb() async {
    final devs = await UsbSerial.listDevices();
    for (final dev in devs) {
      await _connect(dev);
      if (connected) return;
    }
  }

  void _watchPlug() {
    final s = UsbSerial.usbEventStream;
    if (s == null) return;
    _usbEvt = s.listen((e) async {
      if (e.event == UsbEvent.ACTION_USB_ATTACHED && e.device != null) {
        await _connect(e.device!);
      } else if (e.event == UsbEvent.ACTION_USB_DETACHED) _drop();
    });
  }

  Future<void> _connect(UsbDevice dev) async {
    _drop();
    UsbPort? port;
    try { port = await dev.create(); } catch (_) { return; }
    if (port == null) return;
    _port = port;
    if (!await _port!.open()) { _port = null; return; }
    await _port!.setDTR(true);
    await _port!.setRTS(true);
    await _port!.setPortParameters(
        115200, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);
    _port!.inputStream!.listen(
      (Uint8List d) {
        _buf += String.fromCharCodes(d);
        while (_buf.contains('\n')) {
          final i    = _buf.indexOf('\n');
          final line = _buf.substring(0, i).trim();
          _buf       = _buf.substring(i + 1);
          if (line.isNotEmpty) _ingest(line);
        }
      },
      onDone: _drop, onError: (_) => _drop(), cancelOnError: false,
    );
    connected = true;
    usbLabel  = dev.manufacturerName ?? dev.productName ?? 'USB Serial';
    notifyListeners();
  }

  void _drop() {
    _port?.close(); _port = null;
    _buf = ''; connected = false; usbLabel = null;
    notifyListeners();
  }

  // ── Ingest ───────────────────────────────────────────────────

  void _ingest(String line) {
    final p = parsePkt(line);
    if (p == null) return;
    packets.add(p);

    final jsonOrig = p.jsonOriginMac; // origin_mac from JSON

    // ── Register nodes ────────────────────────────────────────
    // Root detection: is_root=true in CSV, OR src=00:00 (root sending)
    // ROOT: src=00:00 AND is_root=true → origin_mac in JSON is the root device MAC
    if (p.src == kRoot && p.isRoot && jsonOrig != null && !isRoutingMac(jsonOrig)) {
      _reg(jsonOrig, isRoot: true, countPkt: true);
      rootMac = jsonOrig;
    } else if (!isRoutingMac(p.src)) {
      _reg(p.src, rssi: p.rssi, countPkt: true);
    }

    // Origin is alive if this is a relay (it sent the message that got forwarded)
    if (jsonOrig != null && !isRoutingMac(jsonOrig) && jsonOrig != p.src) {
      _reg(jsonOrig, countPkt: p.isRelay);
    }

    // Register dest as a node (it received this frame)
    if (!isRoutingMac(p.dest)) {
      _reg(p.dest, countPkt: false);
    }

    // ── Topology edges ────────────────────────────────────────
    // Rule: CSV src↔dest is ALWAYS a proven direct link (they communicated directly)
    // Rule: when fwd=true, CSV origin↔src is also a proven direct link
    //       (src received it from origin and forwarded it)
    // INFO peer list adds/confirms edges with RSSI data
    if (!isRoutingMac(p.src) && !isRoutingMac(p.dest)) {
      _addEdge(p.src, p.dest, rssi: p.rssi, active: true);
    }
    if (p.isRelay && jsonOrig != null && !isRoutingMac(jsonOrig) && !isRoutingMac(p.src)) {
      _addEdge(jsonOrig, p.src, active: true);
    }

    // INFO: update peer list for the node that owns this INFO (jsonOrig)
    // This adds RSSI data and active/inactive status to edges we already know about
    if (p.type == MsgType.info && p.infoPeers.isNotEmpty) {
      final owner = jsonOrig ?? (isRoutingMac(p.src) ? null : p.src);
      if (owner != null && !isRoutingMac(owner)) {
        _reg(owner, countPkt: false);
        final n = nodes[owner]!;
        n.peers.clear();
        for (final pe in p.infoPeers) {
          if (isRoutingMac(pe.mac)) continue;
          n.peers[pe.mac] = pe;
          _reg(pe.mac, countPkt: false);
          // Update edge with real RSSI and active status from INFO
          _addEdge(owner, pe.mac, rssi: pe.rssi, active: pe.active);
        }
      }
    }

    // ── Flash dots — show the full hop chain ──────────────────
    // Every packet we receive represents ONE hop: src physically sent to dest.
    // For forwarded packets we ALSO know the previous hop: origin→src.
    // We fire both dots so the user sees the full path animating.
    final now = DateTime.now();
    flashes.removeWhere((f) => f.t(now) == null);

    // Current hop: src → dest (use CSV dest directly, it's the real next-hop MAC)
    final String? hopTo = isRoutingMac(p.dest)
        ? (p.dest == kRoot ? rootMac : null)  // dest=00:00 → root
        : p.dest;
    final String? hopFrom = isRoutingMac(p.src) ? jsonOrig : p.src;

    if (hopFrom != null && hopTo != null &&
        !isRoutingMac(hopFrom) && !isRoutingMac(hopTo)) {
      final kind = p.type == MsgType.alarm
          ? (p.isRelay ? FlashKind.relay : FlashKind.alarm)
          : p.type == MsgType.info  ? FlashKind.info
          : p.isRelay               ? FlashKind.relay
          : FlashKind.normal;
      flashes.add(Flash(hopFrom, hopTo, kind));
    }

    // Previous hop (for relayed packets): origin → src
    // This shows the incoming leg that we inferred happened just before.
    if (p.isRelay && jsonOrig != null && !isRoutingMac(jsonOrig)
        && hopFrom != null && jsonOrig != hopFrom) {
      final kind = p.type == MsgType.alarm ? FlashKind.alarm : FlashKind.relay;
      flashes.add(Flash(jsonOrig, hopFrom, kind));
    }

    // ── Alarm tracking ────────────────────────────────────────
    if (p.type == MsgType.alarm && p.alarmActive == true) {
      final origin = jsonOrig ?? (isRoutingMac(p.src) ? null : p.src);
      if (origin != null && !isRoutingMac(origin) && (p.alarmName ?? '').isNotEmpty) {
        _reg(origin, countPkt: false);
        final id = '$origin|${p.alarmName}';
        alarms.putIfAbsent(id, () => ActiveAlarm(origin, p.alarmName!)).absorb(p);
        nodes[origin]?.alarmNames.add(p.alarmName!);
      }
    }

    notifyListeners();
  }

  // Add or update an edge between two real device MACs
  void _addEdge(String a, String b, {int? rssi, bool active = true}) {
    if (a.isEmpty || b.isEmpty || a == b) return;
    if (isRoutingMac(a) || isRoutingMac(b)) return;
    _reg(a, countPkt: false);
    _reg(b, countPkt: false);
    // Store on the "a" node's peer map (edge building in TopoScreen merges both directions)
    final n = nodes[a]!;
    final existing = n.peers[b];
    n.peers[b] = _PeerEntry(
      b,
      (rssi != null && rssi != 0) ? rssi : (existing?.rssi ?? 0),
      active || (existing?.active ?? false),
    );
    // Also store reverse so both sides have it
    final nb = nodes[b]!;
    final existingRev = nb.peers[a];
    nb.peers[a] = _PeerEntry(
      a,
      (rssi != null && rssi != 0) ? rssi : (existingRev?.rssi ?? 0),
      active || (existingRev?.active ?? false),
    );
  }

  void _reg(String mac, {int? rssi, bool isRoot = false, bool countPkt = false}) {
    if (mac.isEmpty || isRoutingMac(mac)) return;
    if (!nodes.containsKey(mac)) {
      nodes[mac] = MeshNode(mac, C.nodeClr(_palIdx++));
    }
    final n = nodes[mac]!;
    if (countPkt) { n.pktCount++; n.lastSeen = DateTime.now(); }
    if (countPkt && rssi != null && rssi != 0) n.rssi = rssi;
    if (isRoot) { n.isRoot = true; }
  }

  // ── Mutations ─────────────────────────────────────────────────
  void dismissAlarm(String id) {
    final origin = id.split('|').first;
    alarms.remove(id);
    if (!alarms.keys.any((k) => k.startsWith('$origin|'))) {
      nodes[origin]?.alarmNames.clear();
    }
    notifyListeners();
  }

  Future<void> sendGeral() async {
    if (!connected || _port == null) return;
    _geralSeq++;
    final msg = '00:00:00:00:00:00;99:99:99:99:99:99;00:00:00:00:00:00;'
                '0;$_geralSeq;10;2;true;true;\n';
    await _port!.write(Uint8List.fromList(msg.codeUnits));
    notifyListeners();
  }

  void clearAll() {
    packets.clear(); nodes.clear(); alarms.clear();
    flashes.clear(); _palIdx = 0; _geralSeq = 0; rootMac = null; rootMac = null;
    notifyListeners();
  }

  @override
  void dispose() { _usbEvt?.cancel(); _port?.close(); super.dispose(); }
}

// ═══════════════════════════════════════════════════════════════
//  ROOT PAGE
// ═══════════════════════════════════════════════════════════════
class FireMeshPage extends StatefulWidget {
  const FireMeshPage({super.key});
  @override State<FireMeshPage> createState() => _FireMeshPageState();
}

class _FireMeshPageState extends State<FireMeshPage> with TickerProviderStateMixin {
  late final MeshState           _ms;
  late final AnimationController _alarmAc;
  late final Animation<double>   _alarmAv;
  late final AnimationController _topoAc;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _ms = MeshState()..addListener(_rebuild);
    _alarmAc = AnimationController(vsync: this, duration: const Duration(milliseconds: 800));
    _alarmAv = Tween<double>(begin: 0, end: 1).animate(
        CurvedAnimation(parent: _alarmAc, curve: Curves.easeInOut));
    _topoAc = AnimationController(vsync: this, duration: const Duration(milliseconds: 33))
      ..repeat();
  }

  void _rebuild() {
    if (_ms.hasAlarms && !_alarmAc.isAnimating) _alarmAc.repeat(reverse: true);
    if (!_ms.hasAlarms) { _alarmAc.stop(); _alarmAc.reset(); }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _ms.removeListener(_rebuild); _ms.dispose();
    _alarmAc.dispose(); _topoAc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final land = MediaQuery.of(context).orientation == Orientation.landscape;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent, systemNavigationBarColor: C.surf),
      child: Scaffold(
        backgroundColor: C.bg,
        body: Column(children: [
          _TopBar(ms: _ms, alarmAv: _alarmAv),
          Expanded(child: land
              ? _LandShell(ms: _ms, topoAc: _topoAc, tab: _tab, onTab: (t) => setState(() => _tab = t))
              : _screen(_tab)),
        ]),
        bottomNavigationBar: land ? null : _NavBar(tab: _tab, onTap: (t) => setState(() => _tab = t)),
      ),
    );
  }

  Widget _screen(int t) {
    switch (t) {
      case 0: return FeedScreen(ms: _ms);
      case 1: return TopoScreen(ms: _ms, topoAc: _topoAc);
      case 2: return NodesScreen(ms: _ms);
      default: return const SizedBox.shrink();
    }
  }
}

// ═══════════════════════════════════════════════════════════════
//  TOP BAR
// ═══════════════════════════════════════════════════════════════
class _TopBar extends StatelessWidget {
  final MeshState ms;
  final Animation<double> alarmAv;
  const _TopBar({required this.ms, required this.alarmAv});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return AnimatedBuilder(
      animation: alarmAv,
      builder: (_, __) {
        final bg = ms.hasAlarms
            ? Color.lerp(C.fireD, C.fireD.withOpacity(0.6), alarmAv.value)!
            : C.surf;
        return Container(
          color: bg,
          padding: EdgeInsets.fromLTRB(14, top + 8, 10, 8),
          child: Row(children: [
            Container(width: 36, height: 36,
              decoration: BoxDecoration(color: C.fire.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: C.fire.withOpacity(0.4))),
              child: const Icon(Icons.local_fire_department_rounded, color: C.fire, size: 20)),
            const SizedBox(width: 10),
            _UsbBadge(on: ms.connected),
            const SizedBox(width: 10),
            if (ms.hasAlarms)
              Flexible(child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(mainAxisSize: MainAxisSize.min,
                  children: ms.alarms.values.map((a) => Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: _AlarmChip(a: a, av: alarmAv, onDismiss: () => ms.dismissAlarm(a.id)),
                  )).toList()),
              )),
            const Spacer(),
            _GeralBtn(ms: ms),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: ms.clearAll,
              child: Container(width: 36, height: 36,
                decoration: BoxDecoration(color: C.card,
                    borderRadius: BorderRadius.circular(9), border: Border.all(color: C.line)),
                child: const Icon(Icons.delete_sweep_rounded, size: 18, color: C.t2)),
            ),
          ]),
        );
      },
    );
  }
}

class _UsbBadge extends StatelessWidget {
  final bool on;
  const _UsbBadge({required this.on});
  @override
  Widget build(BuildContext context) {
    final c = on ? C.green : C.t2;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(color: c.withOpacity(0.08),
          borderRadius: BorderRadius.circular(8), border: Border.all(color: c.withOpacity(0.3))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 7, height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: c,
                boxShadow: on ? [BoxShadow(color: c.withOpacity(0.6), blurRadius: 8)] : null)),
        const SizedBox(width: 7),
        Text(on ? 'LIVE' : 'OFFLINE',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.5, color: c)),
      ]),
    );
  }
}

class _AlarmChip extends StatelessWidget {
  final ActiveAlarm a;
  final Animation<double> av;
  final VoidCallback onDismiss;
  const _AlarmChip({required this.a, required this.av, required this.onDismiss});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: av,
    builder: (_, __) => Container(
      padding: const EdgeInsets.fromLTRB(9, 5, 7, 5),
      decoration: BoxDecoration(
        color: Color.lerp(C.fire.withOpacity(0.12), C.fire.withOpacity(0.28), av.value),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: C.fire.withOpacity(0.5 + 0.4 * av.value)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.warning_rounded, color: C.fire, size: 15),
        const SizedBox(width: 7),
        Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(a.name.replaceAll('_', ' ').toUpperCase(),
              style: const TextStyle(color: C.fire, fontSize: 10, fontWeight: FontWeight.w900, letterSpacing: 0.8)),
          Text('${macLabel(a.originMac)}  ·  ${a.directPkts}✓  ${a.relayPkts}⇄  #${a.lastEvtId}',
              style: TextStyle(color: C.fire.withOpacity(0.6), fontSize: 8)),
        ]),
        const SizedBox(width: 9),
        GestureDetector(onTap: onDismiss,
          child: Container(width: 20, height: 20,
            decoration: BoxDecoration(color: C.fire.withOpacity(0.15), borderRadius: BorderRadius.circular(4)),
            child: const Icon(Icons.close_rounded, size: 13, color: C.fire))),
      ]),
    ),
  );
}

class _GeralBtn extends StatefulWidget {
  final MeshState ms;
  const _GeralBtn({required this.ms});
  @override State<_GeralBtn> createState() => _GeralBtnState();
}
class _GeralBtnState extends State<_GeralBtn> with SingleTickerProviderStateMixin {
  late final AnimationController _f;
  @override void initState() { super.initState(); _f = AnimationController(vsync: this, duration: const Duration(milliseconds: 500)); }
  @override void dispose() { _f.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final en = widget.ms.connected;
    return GestureDetector(
      onTap: en ? () async { await widget.ms.sendGeral(); _f.forward(from: 0); } : null,
      child: AnimatedBuilder(
        animation: _f,
        builder: (_, __) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: en
                ? [C.fire, C.fire.withOpacity(0.7)]
                : [C.t3, C.t3.withOpacity(0.5)]),
            borderRadius: BorderRadius.circular(9),
            boxShadow: en ? [BoxShadow(color: C.fire.withOpacity(0.25), blurRadius: 12)] : null,
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.campaign_rounded, size: 17, color: Colors.white),
            const SizedBox(width: 7),
            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('GERAL', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: Colors.white, letterSpacing: 1.5)),
              Text('#${widget.ms.geralSeq}', style: TextStyle(fontSize: 8, color: Colors.white.withOpacity(0.65))),
            ]),
          ]),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════
//  NAV BAR
// ═══════════════════════════════════════════════════════════════
class _NavBar extends StatelessWidget {
  final int tab; final ValueChanged<int> onTap;
  const _NavBar({required this.tab, required this.onTap});
  static const _ico = [Icons.list_rounded, Icons.hub_rounded, Icons.developer_board_rounded];
  static const _lbl = ['LOG', 'TOPOLOGY', 'NODES'];
  @override
  Widget build(BuildContext context) {
    final bot = MediaQuery.of(context).padding.bottom;
    return Container(
      decoration: BoxDecoration(color: C.surf, border: Border(top: BorderSide(color: C.line))),
      padding: EdgeInsets.only(bottom: bot),
      child: Row(children: List.generate(3, (i) {
        final on = tab == i;
        return Expanded(child: GestureDetector(
          onTap: () => onTap(i), behavior: HitTestBehavior.opaque,
          child: Padding(padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              AnimatedContainer(duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                decoration: BoxDecoration(
                    color: on ? C.blue.withOpacity(0.14) : Colors.transparent,
                    borderRadius: BorderRadius.circular(12)),
                child: Icon(_ico[i], size: 24, color: on ? C.blue : C.t2)),
              const SizedBox(height: 3),
              Text(_lbl[i], style: TextStyle(fontSize: 9,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                  color: on ? C.blue : C.t2, letterSpacing: 1.2)),
            ])),
        ));
      })),
    );
  }
}

// ═══════════════════════════════════════════════════════════════
//  LANDSCAPE SHELL
// ═══════════════════════════════════════════════════════════════
class _LandShell extends StatelessWidget {
  final MeshState ms; final AnimationController topoAc;
  final int tab; final ValueChanged<int> onTab;
  const _LandShell({required this.ms, required this.topoAc, required this.tab, required this.onTab});
  static const _ico = [Icons.list_rounded, Icons.hub_rounded, Icons.developer_board_rounded];
  static const _lbl = ['Log', 'Topo', 'Nodes'];
  @override
  Widget build(BuildContext context) => Row(children: [
    Container(width: 64, color: C.surf, child: Column(children: [
      const SizedBox(height: 8),
      ...List.generate(3, (i) {
        final on = tab == i;
        return GestureDetector(onTap: () => onTab(i),
          child: AnimatedContainer(duration: const Duration(milliseconds: 180),
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(
                color: on ? C.blue.withOpacity(0.14) : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: on ? C.blue.withOpacity(0.35) : Colors.transparent)),
            child: Column(children: [
              Icon(_ico[i], size: 20, color: on ? C.blue : C.t2),
              const SizedBox(height: 3),
              Text(_lbl[i], style: TextStyle(fontSize: 8, color: on ? C.blue : C.t2)),
            ])));
      }),
    ])),
    Expanded(child: _screen(tab)),
  ]);
  Widget _screen(int t) {
    switch (t) {
      case 0: return FeedScreen(ms: ms);
      case 1: return TopoScreen(ms: ms, topoAc: topoAc);
      case 2: return NodesScreen(ms: ms);
      default: return const SizedBox.shrink();
    }
  }
}

// ═══════════════════════════════════════════════════════════════
//  SCREEN 1 — RAW LOG FEED
//  Clean, simple — just shows raw data as it arrives.
//  Newest at top. No complex parsing logic shown.
// ═══════════════════════════════════════════════════════════════
class FeedScreen extends StatefulWidget {
  final MeshState ms;
  const FeedScreen({super.key, required this.ms});
  @override State<FeedScreen> createState() => _FeedState();
}

class _FeedState extends State<FeedScreen> {
  final _sc = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.ms.addListener(_onData);
  }

  void _onData() {
    if (!mounted || !_sc.hasClients) return;
    if (_sc.position.pixels > 0) _sc.jumpTo(0);
  }

  @override
  void dispose() {
    widget.ms.removeListener(_onData); _sc.dispose(); super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pkts = widget.ms.packets.reversed.toList();
    if (pkts.isEmpty) {
      return const _Empty(icon: Icons.sensors_rounded, text: 'AWAITING DATA');
    }
    return ListView.builder(
      controller: _sc,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      itemCount: pkts.length,
      itemBuilder: (_, i) => _LogRow(p: pkts[i], nodes: widget.ms.nodes),
    );
  }
}

class _LogRow extends StatelessWidget {
  final Pkt p;
  final Map<String, MeshNode> nodes;
  const _LogRow({required this.p, required this.nodes});

  Color _rssiColor(int rssi) {
    if (rssi == 0)   return C.t2;
    if (rssi >= -60) return C.green;
    if (rssi >= -75) return C.amber;
    return C.fire;
  }

  @override
  Widget build(BuildContext context) {
    final tc       = p.type.color;
    final srcClr   = nodes[p.src]?.color ?? C.t2;
    final origClr  = p.jsonOriginMac != null
        ? (nodes[p.jsonOriginMac!]?.color ?? C.amber)
        : srcClr;
    final isAlarm  = p.type == MsgType.alarm && p.alarmActive == true;
    final isFwd    = p.isRelay; // src ≠ jsonOriginMac

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: isAlarm ? C.fire.withOpacity(0.05) : C.card,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: isAlarm ? C.fire.withOpacity(0.3) : C.line),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // ── Row 1: header ──────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
            child: Row(children: [
              // Type badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(color: tc.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: tc.withOpacity(0.4))),
                child: Text(p.type.label,
                    style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: tc))),
              if (isFwd) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(color: C.purple.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: C.purple.withOpacity(0.35))),
                  child: const Text('FORWARDED',
                      style: TextStyle(fontSize: 8, fontWeight: FontWeight.w800, color: C.purple))),
              ],
              const Spacer(),
              Text(p.timeStr,
                  style: const TextStyle(fontSize: 10, color: C.lbl, fontFamily: 'monospace')),
              if (p.rssi != 0) ...[
                const SizedBox(width: 10),
                Text('${p.rssi} dBm',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700,
                        fontFamily: 'monospace', color: _rssiColor(p.rssi))),
              ],
            ]),
          ),

          // ── Row 2: CSV direct hop (who physically sent to whom) ──
          Container(
            margin: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: C.card2,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: C.lineH),
            ),
            child: Row(children: [
              const Text('HOP ', style: TextStyle(fontSize: 8, color: C.lbl, letterSpacing: 1, fontWeight: FontWeight.w700)),
              _MacChip(mac: p.src, color: srcClr, label: 'SRC'),
              const _Arrow(),
              _MacChip(mac: p.dest, color: C.t2, label: 'DEST'),
            ]),
          ),

          // ── Row 3: JSON true origin → final destination ─────────
          if (p.jsonOriginMac != null && p.jsonOriginMac != p.src)
            Container(
              margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: isAlarm ? C.fire.withOpacity(0.06) : C.purple.withOpacity(0.04),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: isAlarm ? C.fire.withOpacity(0.2) : C.purple.withOpacity(0.2)),
              ),
              child: Row(children: [
                const Text('MSG ', style: TextStyle(fontSize: 8, color: C.lbl, letterSpacing: 1, fontWeight: FontWeight.w700)),
                _MacChip(mac: p.jsonOriginMac!, color: origClr, label: 'ORIGIN'),
                const _Arrow(),
                _MacChip(mac: kRoot, color: C.purple, label: 'ROOT'),
                if (isAlarm && p.alarmName != null) ...[
                  const SizedBox(width: 10),
                  const Icon(Icons.warning_rounded, size: 12, color: C.fire),
                  const SizedBox(width: 4),
                  Flexible(child: Text(
                    p.alarmName!.replaceAll('_', ' ').toUpperCase(),
                    style: const TextStyle(fontSize: 9, color: C.fire, fontWeight: FontWeight.w800),
                    overflow: TextOverflow.ellipsis)),
                  if (p.alarmEventId != null) ...[
                    const SizedBox(width: 6),
                    Text('#${p.alarmEventId}',
                        style: TextStyle(fontSize: 8, color: C.fire.withOpacity(0.5), fontFamily: 'monospace')),
                  ],
                ],
              ]),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              child: Row(children: [
                const Text('MSG ', style: TextStyle(fontSize: 8, color: C.lbl, letterSpacing: 1, fontWeight: FontWeight.w700)),
                Text('direct transmission', style: const TextStyle(fontSize: 9, color: C.t2)),
                if (isAlarm && p.alarmName != null) ...[
                  const SizedBox(width: 10),
                  const Icon(Icons.warning_rounded, size: 12, color: C.fire),
                  const SizedBox(width: 4),
                  Text(p.alarmName!.replaceAll('_', ' ').toUpperCase(),
                      style: const TextStyle(fontSize: 9, color: C.fire, fontWeight: FontWeight.w800)),
                  if (p.alarmEventId != null)
                    Text('  #${p.alarmEventId}',
                        style: TextStyle(fontSize: 8, color: C.fire.withOpacity(0.5), fontFamily: 'monospace')),
                ],
              ]),
            ),
        ]),
      ),
    );
  }
}

class _MacChip extends StatelessWidget {
  final String mac, label;
  final Color  color;
  const _MacChip({required this.mac, required this.color, required this.label});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(color: color.withOpacity(0.1), borderRadius: BorderRadius.circular(5)),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: TextStyle(fontSize: 7, color: color.withOpacity(0.6),
          letterSpacing: 0.8, fontWeight: FontWeight.w700)),
      Text(macLabel(mac), style: TextStyle(fontSize: 12,
          fontWeight: FontWeight.w900, color: color, fontFamily: 'monospace')),
    ]),
  );
}

class _Arrow extends StatelessWidget {
  const _Arrow();
  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.symmetric(horizontal: 5),
    child: Icon(Icons.east_rounded, size: 14, color: C.t3),
  );
}

// ═══════════════════════════════════════════════════════════════
//  SCREEN 2 — TOPOLOGY
//  Root always at top-centre.
//  All other nodes arranged by BFS hop-distance from root.
//  Edges come from INFO packets (origin_mac's peer list).
//  Flash dots: RED=alarm, PURPLE=forwarded/relay, AMBER=info.
// ═══════════════════════════════════════════════════════════════
class TopoScreen extends StatefulWidget {
  final MeshState ms;
  final AnimationController topoAc;
  const TopoScreen({super.key, required this.ms, required this.topoAc});
  @override State<TopoScreen> createState() => _TopoState();
}

class _TopoState extends State<TopoScreen> {
  final _txCtrl = TransformationController();
  double _scale = 1.0;

  void _zoom(double factor) {
    setState(() {
      _scale = (_scale * factor).clamp(0.3, 4.0);
      _txCtrl.value = Matrix4.identity()..scale(_scale);
    });
  }

  @override
  void dispose() { _txCtrl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final ms    = widget.ms;
    final nodes = ms.nodes;

    if (nodes.isEmpty) {
      return const _Empty(icon: Icons.hub_rounded, text: 'NO NODES DISCOVERED YET');
    }

    // Build edges from each node's peer map
    // Key: sorted "A|B", value: _Edge(rssi, active)
    final edges = <String, _Edge>{};
    for (final n in nodes.values) {
      for (final e in n.peers.entries) {
        if (!nodes.containsKey(e.key)) continue;
        final parts = [n.mac, e.key]..sort();
        final key   = '${parts[0]}|${parts[1]}';
        final ex    = edges[key];
        edges[key]  = _Edge(
          rssi:   e.value.rssi != 0 ? e.value.rssi : (ex?.rssi ?? 0),
          active: e.value.active || (ex?.active ?? false),
        );
      }
    }

    final nodeList   = nodes.values.toList();
    final alarmCount = nodes.values.where((n) => n.hasAlarm).length;
    final idleCount  = nodes.values.where((n) => !n.alive).length;

    return Column(children: [
      // Stats
      Container(color: C.surf, padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: Row(children: [
          _Stat(lbl: 'NODES',  val: '${nodes.length}', c: C.cyan,  icon: Icons.device_hub_rounded),
          const SizedBox(width: 7),
          _Stat(lbl: 'LINKS',  val: '${edges.length}', c: C.blue,  icon: Icons.share_rounded),
          const SizedBox(width: 7),
          _Stat(lbl: 'ALARMS', val: '$alarmCount',     c: C.fire,  icon: Icons.warning_rounded),
          const SizedBox(width: 7),
          _Stat(lbl: 'IDLE',   val: '$idleCount',      c: C.t2,    icon: Icons.power_off_rounded),
        ])),
      Container(height: 1, color: C.line),

      // Canvas
      Expanded(child: Stack(children: [
        InteractiveViewer(
          transformationController: _txCtrl,
          minScale: 0.2, maxScale: 5.0,
          onInteractionUpdate: (d) => _scale = _txCtrl.value.getMaxScaleOnAxis(),
          child: AnimatedBuilder(
            animation: widget.topoAc,
            builder: (_, __) => CustomPaint(
              painter: _TopoPainter(
                nodeList: nodeList, edges: edges,
                flashes: ms.flashes, now: DateTime.now(),
                rootMac: ms.rootMac,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
        // Zoom buttons
        Positioned(right: 12, bottom: 12, child: Column(children: [
          _ZBtn(icon: Icons.add,            onTap: () => _zoom(1.3)),
          const SizedBox(height: 8),
          _ZBtn(icon: Icons.remove,         onTap: () => _zoom(0.77)),
          const SizedBox(height: 8),
          _ZBtn(icon: Icons.fit_screen_rounded, onTap: () => setState(() {
            _scale = 1.0; _txCtrl.value = Matrix4.identity();
          })),
        ])),
      ])),

      // Legend
      Container(color: C.surf, padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
        child: Row(children: [
          Expanded(child: SingleChildScrollView(scrollDirection: Axis.horizontal,
            child: Row(children: nodeList.map((n) => Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(
                    shape: BoxShape.circle, color: n.alive ? n.color : C.t3,
                    boxShadow: n.alive ? [BoxShadow(color: n.color.withOpacity(0.5), blurRadius: 5)] : null)),
                const SizedBox(width: 7),
                Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(n.label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: n.alive ? n.color : C.t2)),
                    if (n.isRoot)   ...[const SizedBox(width: 4), _Tag(lbl: 'ROOT', c: C.purple)],
                    if (!n.alive)   ...[const SizedBox(width: 4), _Tag(lbl: 'OFF',  c: C.t2)],
                    if (n.hasAlarm) ...[const SizedBox(width: 3), const Icon(Icons.warning_rounded, size: 11, color: C.fire)],
                  ]),
                  if (n.rssi != 0)
                    Text('${n.rssi} dBm', style: TextStyle(fontSize: 8,
                        color: n.rssi >= -60 ? C.green : n.rssi >= -75 ? C.amber : C.fire)),
                ]),
              ]),
            )).toList()),
          )),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
            _DotKey(color: C.fire,   label: 'ALARM'),
            const SizedBox(height: 3),
            _DotKey(color: C.purple, label: 'RELAY'),
            const SizedBox(height: 3),
            _DotKey(color: C.amber,  label: 'INFO'),
          ]),
        ])),
    ]);
  }
}

class _Edge { final int rssi; final bool active; const _Edge({required this.rssi, required this.active}); }

class _ZBtn extends StatelessWidget {
  final IconData icon; final VoidCallback onTap;
  const _ZBtn({required this.icon, required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(onTap: onTap,
    child: Container(width: 40, height: 40,
      decoration: BoxDecoration(color: C.card.withOpacity(0.92),
          borderRadius: BorderRadius.circular(10), border: Border.all(color: C.lineH)),
      child: Icon(icon, size: 20, color: C.t1)));
}

class _Stat extends StatelessWidget {
  final String lbl, val; final Color c; final IconData icon;
  const _Stat({required this.lbl, required this.val, required this.c, required this.icon});
  @override
  Widget build(BuildContext context) => Expanded(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(9), border: Border.all(color: C.line)),
      child: Row(children: [
        Icon(icon, size: 15, color: c),
        const SizedBox(width: 7),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(lbl, style: TextStyle(fontSize: 8, color: c.withOpacity(0.65), letterSpacing: 0.8)),
          Text(val, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: c)),
        ])),
      ]),
    ),
  );
}

class _DotKey extends StatelessWidget {
  final Color color; final String label;
  const _DotKey({required this.color, required this.label});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
    Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: color,
        boxShadow: [BoxShadow(color: color.withOpacity(0.6), blurRadius: 4)])),
    const SizedBox(width: 5),
    Text(label, style: TextStyle(fontSize: 8, color: color, fontWeight: FontWeight.w700)),
  ]);
}

// ─── Topology Painter ─────────────────────────────────────────
class _TopoPainter extends CustomPainter {
  final List<MeshNode>     nodeList;
  final Map<String, _Edge> edges;
  final List<Flash>        flashes;
  final DateTime           now;
  final String?            rootMac;
  const _TopoPainter({required this.nodeList, required this.edges,
      required this.flashes, required this.now, this.rootMac});

  // ── Layout: root at top, BFS levels below ─────────────────
  Map<String, Offset> _layout(Size sz) {
    final pos = <String, Offset>{};
    if (nodeList.isEmpty) return pos;
    final cx = sz.width / 2;
    const topPad   = 50.0;
    const levelGap = 150.0;
    const minGap   = 120.0;

    if (nodeList.length == 1) {
      pos[nodeList.first.mac] = Offset(cx, topPad);
      return pos;
    }

    // Find root — use authoritative rootMac, fall back to n.isRoot
    MeshNode? root;
    if (rootMac != null) {
      try { root = nodeList.firstWhere((n) => n.mac == rootMac); } catch (_) {}
    }
    root ??= nodeList.where((n) => n.isRoot).firstOrNull;

    // Build adjacency
    final adj = <String, Set<String>>{};
    for (final n in nodeList) adj[n.mac] = {};
    for (final key in edges.keys) {
      final p = key.split('|');
      if (p.length == 2) { adj[p[0]]!.add(p[1]); adj[p[1]]!.add(p[0]); }
    }

    // BFS from root
    final level = <String, int>{};
    if (root != null) {
      final queue = [root.mac];
      level[root.mac] = 0;
      while (queue.isNotEmpty) {
        final cur = queue.removeAt(0);
        for (final nb in adj[cur]!) {
          if (!level.containsKey(nb)) {
            level[nb] = level[cur]! + 1;
            queue.add(nb);
          }
        }
      }
    }
    // Unreachable nodes → last level
    final maxLevel = level.values.isEmpty ? 0 : level.values.reduce(max);
    for (final n in nodeList) {
      if (!level.containsKey(n.mac)) level[n.mac] = maxLevel + 1;
    }

    // Group by level
    final byLevel = <int, List<String>>{};
    for (final e in level.entries) {
      byLevel.putIfAbsent(e.value, () => []).add(e.key);
    }

    // Assign positions
    final levels = byLevel.keys.toList()..sort();
    for (final lv in levels) {
      final macs = byLevel[lv]!;
      final count = macs.length;
      final rowW  = ((count - 1) * minGap).clamp(0.0, sz.width - 80);
      final startX = cx - rowW / 2;
      final y = topPad + lv * levelGap;
      for (int i = 0; i < count; i++) {
        final x = count == 1 ? cx : startX + i * (count > 1 ? rowW / (count - 1) : 0);
        pos[macs[i]] = Offset(x, y);
      }
    }
    return pos;
  }

  Color _sig(int rssi) {
    if (rssi == 0)   return C.t2;
    if (rssi >= -60) return C.green;
    if (rssi >= -75) return C.amber;
    return C.fire;
  }

  @override
  void paint(Canvas canvas, Size sz) {
    if (nodeList.isEmpty || sz.width < 10 || sz.height < 10) return;
    final pos     = _layout(sz);
    final nodeMap = <String, MeshNode>{ for (final n in nodeList) n.mac: n };

    // 1. Edges
    for (final e in edges.entries) {
      final p = e.key.split('|');
      if (p.length != 2) continue;
      final from = pos[p[0]]; final to = pos[p[1]];
      if (from == null || to == null) continue;
      final nA = nodeMap[p[0]]; final nB = nodeMap[p[1]];
      if (nA == null || nB == null) continue;
      final both = nA.alive && nB.alive;
      if (!both || !e.value.active) {
        _dash(canvas, from, to, Paint()..color = C.t3.withOpacity(0.35)..strokeWidth = 1.0);
        continue;
      }
      final clr = nA.isRoot ? nB.color : nA.color;
      canvas.drawLine(from, to, Paint()..color = clr.withOpacity(0.08)..strokeWidth = 12
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8));
      canvas.drawLine(from, to, Paint()..color = clr.withOpacity(0.40)..strokeWidth = 2.0);
      if (e.value.rssi != 0) {
        final mid = Offset((from.dx + to.dx) / 2, (from.dy + to.dy) / 2);
        _text(canvas, '${e.value.rssi} dBm', mid, _sig(e.value.rssi), 10, FontWeight.w700, shadow: true);
      }
    }

    // 2. Flash dots
    for (final f in flashes) {
      final t = f.t(now); if (t == null) continue;
      final from = pos[f.from]; final to = pos[f.to];
      if (from == null || to == null) continue;
      final src   = nodeMap[f.from] ?? nodeList.first;
      final clr   = f.color(src.color);
      final ease  = t < 0.5 ? 2*t*t : 1 - pow(-2*t+2, 2)/2;
      final dp    = Offset.lerp(from, to, ease.toDouble())!;
      final alpha = t > 0.8 ? (1.0 - t) / 0.2 : 1.0;
      canvas.drawCircle(dp, 12, Paint()..color = clr.withOpacity(0.28*alpha)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8));
      canvas.drawCircle(dp, 6,  Paint()..color = clr.withOpacity(0.95*alpha));
    }

    // 3. Nodes
    for (final n in nodeList) {
      final p = pos[n.mac]; if (p == null) continue;
      if (!n.alive) {
        canvas.drawCircle(p, 26, Paint()..color = C.card);
        _dashCircle(canvas, p, 26, Paint()..color = C.t3..strokeWidth = 1.5);
        canvas.drawCircle(p, 8, Paint()..color = n.color.withOpacity(0.18));
        _text(canvas, n.label,   p + const Offset(0, 34), C.t2, 12, FontWeight.w700);
        _text(canvas, 'OFFLINE', p + const Offset(0, 47), C.t3,  9, FontWeight.w500);
        continue;
      }
      final pulse = (sin(now.millisecondsSinceEpoch / 800.0) * 0.5 + 0.5);
      canvas.drawCircle(p, 30 + 7*pulse, Paint()..color = n.color.withOpacity(0.055*(1-pulse)));
      if (n.hasAlarm) canvas.drawCircle(p, 34 + 9*pulse, Paint()..color = C.fire.withOpacity(0.09+0.07*pulse));
      // Root crown
      final _isRootNode = rootMac != null && n.mac == rootMac;
      if (_isRootNode) {
        canvas.drawCircle(p, 32, Paint()..color = C.purple.withOpacity(0.55)
            ..strokeWidth = 3.0..style = PaintingStyle.stroke);
        canvas.drawCircle(p, 37, Paint()..color = C.purple.withOpacity(0.18)
            ..strokeWidth = 1.5..style = PaintingStyle.stroke);
        // Crown spikes
        final _sp = Paint()..color = C.purple.withOpacity(0.85);
        for (int _i = 0; _i < 5; _i++) {
          final _b = -3.14159/2 + (_i - 2) * 0.44;
          final _tr = 38.0 + (_i % 2 == 0 ? 14.0 : 7.0);
          final _tip = p + Offset(_tr*cos(_b), _tr*sin(_b));
          final _bl  = p + Offset(32*cos(_b-0.17), 32*sin(_b-0.17));
          final _br  = p + Offset(32*cos(_b+0.17), 32*sin(_b+0.17));
          canvas.drawPath(Path()..moveTo(_tip.dx,_tip.dy)..lineTo(_bl.dx,_bl.dy)..lineTo(_br.dx,_br.dy)..close(), _sp);
        }
      }
      final _dR = _isRootNode ? 30.0 : 26.0;
      canvas.drawCircle(p, _dR, Paint()..color = C.card);
      canvas.drawCircle(p, _dR, Paint()
        ..color = n.hasAlarm ? C.fire.withOpacity(0.9)
            : (_isRootNode ? C.purple.withOpacity(0.85) : n.color.withOpacity(0.65))
        ..strokeWidth = (_isRootNode || n.hasAlarm) ? 3.0 : 2.2..style = PaintingStyle.stroke);
      canvas.drawCircle(p, _dR*0.5, Paint()..color = (_isRootNode ? C.purple : n.color).withOpacity(0.14));
      canvas.drawCircle(p, _isRootNode ? 10.0 : 8.0, Paint()..color = (_isRootNode ? C.purple : n.color)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
      canvas.drawCircle(p, _isRootNode ? 7.0 : 5.0, Paint()..color = (_isRootNode ? C.purple : n.color));
      if (_isRootNode) _text(canvas, 'ROOT', p, Colors.white.withOpacity(0.9), 8, FontWeight.w900);
      if (n.hasAlarm) {
        final bp = p + const Offset(19, -19);
        canvas.drawCircle(bp, 10, Paint()..color = C.bg);
        canvas.drawCircle(bp, 10, Paint()..color = C.fire..style = PaintingStyle.stroke..strokeWidth = 2.0);
        _text(canvas, '!', bp, C.fire, 12, FontWeight.w900);
      }
      if (n.peers.isNotEmpty) {
        final bp = p + const Offset(19, 19);
        canvas.drawCircle(bp, 10, Paint()..color = C.bg);
        canvas.drawCircle(bp, 10, Paint()..color = n.color.withOpacity(0.65)..style = PaintingStyle.stroke..strokeWidth = 1.5);
        _text(canvas, '${n.peers.length}', bp, n.color, 10, FontWeight.w800);
      }
      final _lY = _isRootNode ? 38.0 : 34.0;
      _text(canvas, n.label, p + Offset(0, _lY),
          _isRootNode ? C.purple : n.color, 13, FontWeight.w900, shadow: true);
      if (n.rssi != 0) _text(canvas, '${n.rssi} dBm', p + Offset(0, _lY+13),
          _sig(n.rssi), 9, FontWeight.w500);
    }
  }

  void _dash(Canvas c, Offset from, Offset to, Paint paint) {
    final dir = to - from; final len = dir.distance; if (len < 1) return;
    final u = dir / len; double t = 0;
    while (t < len) { c.drawLine(from+u*t, from+u*(t+5<len?t+5:len), paint); t += 9; }
  }

  void _dashCircle(Canvas c, Offset ctr, double r, Paint paint) {
    for (int i = 0; i < 18; i += 2) {
      final a1 = (2*3.14159*i/18) - 3.14159/2;
      final a2 = (2*3.14159*(i+1)/18) - 3.14159/2;
      c.drawArc(Rect.fromCircle(center: ctr, radius: r), a1, a2-a1, false, paint);
    }
  }

  void _text(Canvas c, String s, Offset ctr, Color col, double sz, FontWeight fw, {bool shadow = false}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(color: col, fontSize: sz, fontWeight: fw,
          shadows: shadow ? [Shadow(color: C.bg, blurRadius: 8)] : null)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, ctr - Offset(tp.width/2, tp.height/2));
  }

  @override
  bool shouldRepaint(_TopoPainter o) =>
      o.nodeList.length != nodeList.length || o.edges.length != edges.length ||
      o.rootMac != rootMac || flashes.isNotEmpty;
}

// ═══════════════════════════════════════════════════════════════
//  SCREEN 3 — NODES
// ═══════════════════════════════════════════════════════════════
class NodesScreen extends StatefulWidget {
  final MeshState ms;
  const NodesScreen({super.key, required this.ms});
  @override State<NodesScreen> createState() => _NodesState();
}
class _NodesState extends State<NodesScreen> {
  String? _sel;
  @override
  Widget build(BuildContext context) {
    final nodes = widget.ms.nodes;
    if (nodes.isEmpty) return const _Empty(icon: Icons.developer_board_rounded, text: 'NO NODES DISCOVERED');
    final portrait = MediaQuery.of(context).orientation == Orientation.portrait;
    final list = _NodeList(nodes: nodes.values.toList(), sel: _sel, onSel: (m) => setState(() => _sel = _sel == m ? null : m));
    final detail = _sel == null
        ? const _Empty(icon: Icons.touch_app_rounded, text: 'TAP A NODE')
        : _NodeDetail(node: nodes[_sel]!, ms: widget.ms);
    if (portrait) {
      return _sel == null ? list : Column(children: [
        SizedBox(height: 185, child: list), Container(height: 1, color: C.line), Expanded(child: detail),
      ]);
    }
    return Row(children: [SizedBox(width: 220, child: list), Container(width: 1, color: C.line), Expanded(child: detail)]);
  }
}

class _NodeList extends StatelessWidget {
  final List<MeshNode> nodes; final String? sel; final ValueChanged<String> onSel;
  const _NodeList({required this.nodes, required this.sel, required this.onSel});
  @override
  Widget build(BuildContext context) => Container(color: C.surf,
    child: ListView.builder(
      padding: const EdgeInsets.all(10), itemCount: nodes.length,
      itemBuilder: (_, i) {
        final n = nodes[i]; final on = sel == n.mac;
        return GestureDetector(onTap: () => onSel(n.mac),
          child: AnimatedContainer(duration: const Duration(milliseconds: 170),
            margin: const EdgeInsets.only(bottom: 8), padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: on ? n.color.withOpacity(0.1) : C.card, borderRadius: BorderRadius.circular(11),
              border: Border.all(color: on ? n.color.withOpacity(0.5) : (n.hasAlarm ? C.fire.withOpacity(0.4) : C.line), width: on||n.hasAlarm ? 1.5 : 1)),
            child: Row(children: [
              Container(width: 12, height: 12, decoration: BoxDecoration(shape: BoxShape.circle,
                  color: n.alive ? n.color : C.t3,
                  boxShadow: n.alive ? [BoxShadow(color: n.color.withOpacity(0.55), blurRadius: 8)] : null)),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Text(n.label, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: on ? n.color : (n.alive ? C.t1 : C.t2))),
                  if (n.isRoot)   ...[const SizedBox(width: 6), _Tag(lbl: 'ROOT',  c: C.purple)],
                  if (!n.alive)   ...[const SizedBox(width: 6), _Tag(lbl: 'IDLE',  c: C.t2)],
                  if (n.hasAlarm) ...[const SizedBox(width: 6), _Tag(lbl: '⚠ ALARM', c: C.fire)],
                ]),
                const SizedBox(height: 2),
                Text('${n.peers.length} peers  ·  ${n.rssi != 0 ? "${n.rssi} dBm" : "—"}',
                    style: const TextStyle(fontSize: 10, color: C.t2)),
              ])),
            ]),
          ));
      },
    ));
}

class _NodeDetail extends StatelessWidget {
  final MeshNode node; final MeshState ms;
  const _NodeDetail({required this.node, required this.ms});
  String _ago(DateTime dt) {
    final d = DateTime.now().difference(dt);
    if (d.inSeconds < 60) return '${d.inSeconds}s ago';
    if (d.inMinutes < 60) return '${d.inMinutes}m ago';
    return '${d.inHours}h ago';
  }
  @override
  Widget build(BuildContext context) {
    final myPkts = ms.packets.where((p) => p.src == node.mac || p.trueOrigin == node.mac).toList();
    final nodeAlarms = ms.alarms.values.where((a) => a.originMac == node.mac).toList();
    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Header
        Container(padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: node.color.withOpacity(0.07),
              borderRadius: BorderRadius.circular(13), border: Border.all(color: node.color.withOpacity(0.28))),
          child: Row(children: [
            Container(width: 52, height: 52,
              decoration: BoxDecoration(shape: BoxShape.circle, color: node.color.withOpacity(0.15),
                  border: Border.all(color: node.color.withOpacity(0.5), width: 2),
                  boxShadow: [BoxShadow(color: node.color.withOpacity(0.2), blurRadius: 14)]),
              child: Center(child: Text(node.label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: node.color)))),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(node.mac, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: C.t1, fontFamily: 'monospace')),
              const SizedBox(height: 4),
              Row(children: [
                Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle,
                    color: node.alive ? C.green : C.t2,
                    boxShadow: node.alive ? [BoxShadow(color: C.green.withOpacity(0.55), blurRadius: 5)] : null)),
                const SizedBox(width: 5),
                Text(node.alive ? 'ACTIVE' : 'IDLE', style: TextStyle(fontSize: 10, color: node.alive ? C.green : C.t2, letterSpacing: 1)),
                const SizedBox(width: 10),
                Text(_ago(node.lastSeen), style: const TextStyle(fontSize: 10, color: C.t2)),
                if (node.isRoot) ...[const SizedBox(width: 8), _Tag(lbl: 'ROOT NODE', c: C.purple)],
              ]),
            ])),
            if (node.rssi != 0) Column(children: [
              Text('${node.rssi}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900,
                  color: node.rssi >= -60 ? C.green : node.rssi >= -75 ? C.amber : C.fire)),
              const Text('dBm', style: TextStyle(fontSize: 9, color: C.t2)),
            ]),
          ])),
        const SizedBox(height: 12),
        // Stats
        Row(children: [
          _NStat(lbl: 'PACKETS', val: '${node.pktCount}', c: node.color, icon: Icons.inbox_rounded),
          const SizedBox(width: 7),
          _NStat(lbl: 'PEERS',   val: '${node.peers.length}', c: C.blue, icon: Icons.share_rounded),
          const SizedBox(width: 7),
          _NStat(lbl: 'ALARMS',  val: '${nodeAlarms.length}', c: C.fire, icon: Icons.warning_rounded),
        ]),

        if (nodeAlarms.isNotEmpty) ...[
          const SizedBox(height: 16),
          _SecHd(lbl: 'ACTIVE ALARMS', cnt: nodeAlarms.length, c: C.fire),
          const SizedBox(height: 8),
          ...nodeAlarms.map((a) => Container(
            margin: const EdgeInsets.only(bottom: 7), padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: C.fire.withOpacity(0.06), borderRadius: BorderRadius.circular(9),
                border: Border.all(color: C.fire.withOpacity(0.28))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.warning_rounded, size: 16, color: C.fire), const SizedBox(width: 8),
                Expanded(child: Text(a.name.replaceAll('_',' ').toUpperCase(),
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w900, color: C.fire))),
                Text('#${a.lastEvtId}', style: const TextStyle(fontSize: 10, color: C.t2, fontFamily: 'monospace')),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                _Pill(l: 'DIRECT', v: '${a.directPkts}', c: C.fire),
                const SizedBox(width: 7),
                _Pill(l: 'RELAY',  v: '${a.relayPkts}',  c: C.purple),
                const SizedBox(width: 7),
                _Pill(l: 'TOTAL',  v: '${a.total}',       c: C.amber),
              ]),
            ]))),
        ],

        if (node.peers.isNotEmpty) ...[
          const SizedBox(height: 16),
          _SecHd(lbl: 'DIRECT PEERS', cnt: node.peers.length, c: C.cyan),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: node.peers.entries.map((e) {
            final ac = e.value.active ? C.green : C.t2;
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(color: ac.withOpacity(0.07), borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: ac.withOpacity(0.3))),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: ac,
                    boxShadow: e.value.active ? [BoxShadow(color: ac.withOpacity(0.55), blurRadius: 5)] : null)),
                const SizedBox(width: 8),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(macLabel(e.key), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900,
                      color: e.value.active ? C.t1 : C.t2, fontFamily: 'monospace')),
                  if (e.value.rssi != 0)
                    Text('${e.value.rssi} dBm', style: TextStyle(fontSize: 9,
                        color: e.value.rssi >= -60 ? C.green : e.value.rssi >= -75 ? C.amber : C.fire)),
                ]),
              ]),
            );
          }).toList()),
        ],

        if (myPkts.isNotEmpty) ...[
          const SizedBox(height: 16),
          _SecHd(lbl: 'RECENT PACKETS', cnt: myPkts.length, c: C.lbl),
          const SizedBox(height: 8),
          ...myPkts.reversed.take(20).map((p) => Container(
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(7), border: Border.all(color: C.line)),
            child: Row(children: [
              Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(color: p.type.color.withOpacity(0.12), borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: p.type.color.withOpacity(0.35))),
                child: Text(p.type.label, style: TextStyle(fontSize: 8, fontWeight: FontWeight.w800, color: p.type.color))),
              const SizedBox(width: 9),
              Text(p.timeStr, style: const TextStyle(fontSize: 10, color: C.t2, fontFamily: 'monospace')),
              const SizedBox(width: 9),
              Text('${macLabel(p.src)}→${macLabel(p.dest)}',
                  style: const TextStyle(fontSize: 11, color: C.t1, fontFamily: 'monospace', fontWeight: FontWeight.w700)),
              if (p.isRelay) ...[const SizedBox(width: 5), _Tag(lbl: 'FWD', c: C.purple)],
              const Spacer(),
              if (p.rssi != 0)
                Text('${p.rssi} dBm', style: TextStyle(fontSize: 9, fontFamily: 'monospace',
                    color: p.rssi >= -60 ? C.green : p.rssi >= -75 ? C.amber : C.fire)),
            ]),
          )),
        ],
        const SizedBox(height: 20),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════
//  SHARED MICRO WIDGETS
// ═══════════════════════════════════════════════════════════════
class _Tag extends StatelessWidget {
  final String lbl; final Color c;
  const _Tag({required this.lbl, required this.c});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(color: c.withOpacity(0.11), borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.withOpacity(0.35))),
    child: Text(lbl, style: TextStyle(fontSize: 8, fontWeight: FontWeight.w800, color: c, letterSpacing: 0.7)));
}

class _Pill extends StatelessWidget {
  final String l, v; final Color c;
  const _Pill({required this.l, required this.v, required this.c});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(color: c.withOpacity(0.09), borderRadius: BorderRadius.circular(5),
        border: Border.all(color: c.withOpacity(0.22))),
    child: RichText(text: TextSpan(children: [
      TextSpan(text: '$l  ', style: TextStyle(fontSize: 7, color: c.withOpacity(0.55), fontWeight: FontWeight.w600)),
      TextSpan(text: v, style: TextStyle(fontSize: 10, color: c, fontWeight: FontWeight.w800, fontFamily: 'monospace')),
    ])));
}

class _NStat extends StatelessWidget {
  final String lbl, val; final Color c; final IconData icon;
  const _NStat({required this.lbl, required this.val, required this.c, required this.icon});
  @override
  Widget build(BuildContext context) => Expanded(
    child: Container(padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(9), border: Border.all(color: C.line)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: c), const SizedBox(height: 4),
        Text(val, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: c)),
        Text(lbl, style: TextStyle(fontSize: 7, color: c.withOpacity(0.55), letterSpacing: 0.8)),
      ])));
}

class _SecHd extends StatelessWidget {
  final String lbl; final int cnt; final Color c;
  const _SecHd({required this.lbl, required this.cnt, required this.c});
  @override
  Widget build(BuildContext context) => Row(children: [
    Text(lbl, style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1.8, color: c.withOpacity(0.65))),
    const SizedBox(width: 7),
    Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: c.withOpacity(0.12), borderRadius: BorderRadius.circular(8)),
      child: Text('$cnt', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: c))),
  ]);
}

class _Empty extends StatelessWidget {
  final IconData icon; final String text;
  const _Empty({required this.icon, required this.text});
  @override
  Widget build(BuildContext context) => Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
    Icon(icon, size: 48, color: C.t3), const SizedBox(height: 14),
    Text(text, style: const TextStyle(fontSize: 11, letterSpacing: 2.5, color: C.t2, fontWeight: FontWeight.w600)),
  ]));
}