import 'package:flutter/material.dart';
import 'package:usb_serial/usb_serial.dart';
import 'dart:typed_data';
import 'dart:async';
import 'dart:math';

// void main() {
//   WidgetsFlutterBinding.ensureInitialized();
//   runApp(const FireMeshApp());
// }

class FireMeshApp extends StatelessWidget {
  const FireMeshApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FireMesh Central',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: AppTheme.bg,
        
      ),
      home: const FireMeshHome(),
    );
  }
}

// ─────────────────────────────────────────────────────────────
//  THEME
// ─────────────────────────────────────────────────────────────

class AppTheme {
  static const bg         = Color(0xFF060810);
  static const surface    = Color(0xFF0D1017);
  static const card       = Color(0xFF111520);
  static const cardHover  = Color(0xFF171C2E);
  static const border     = Color(0xFF1E2435);
  static const borderGlow = Color(0xFF2A3050);

  static const textPri  = Color(0xFFECEEF4);
  static const textSec  = Color(0xFF5A6480);
  static const textMuted= Color(0xFF353D55);

  static const fire     = Color(0xFFFF4020);
  static const fireGlow = Color(0xFFFF6040);
  static const blue     = Color(0xFF2979FF);
  static const green    = Color(0xFF00E676);
  static const yellow   = Color(0xFFFFD740);
  static const purple   = Color(0xFFAA00FF);
  static const cyan     = Color(0xFF00E5FF);
  static const orange   = Color(0xFFFF6D00);

  // device palette
  static const List<Color> devicePalette = [
    Color(0xFF2979FF),
    Color(0xFF00E676),
    Color(0xFFFFD740),
    Color(0xFFAA00FF),
    Color(0xFF00E5FF),
    Color(0xFFFF6D00),
    Color(0xFFFF4081),
    Color(0xFF69F0AE),
  ];
}

// ─────────────────────────────────────────────────────────────
//  DATA MODEL
// ─────────────────────────────────────────────────────────────

enum MsgType { discovery, data, ack, info, unknown }

extension MsgTypeExt on MsgType {
  String get label {
    switch (this) {
      case MsgType.discovery: return 'DISC';
      case MsgType.data:      return 'DATA';
      case MsgType.ack:       return 'ACK';
      case MsgType.info:      return 'INFO';
      case MsgType.unknown:   return 'RAW';
    }
  }

  Color get color {
    switch (this) {
      case MsgType.discovery: return AppTheme.cyan;
      case MsgType.data:      return AppTheme.blue;
      case MsgType.ack:       return AppTheme.green;
      case MsgType.info:      return AppTheme.yellow;
      case MsgType.unknown:   return AppTheme.textSec;
    }
  }

  IconData get icon {
    switch (this) {
      case MsgType.discovery: return Icons.radar_rounded;
      case MsgType.data:      return Icons.send_rounded;
      case MsgType.ack:       return Icons.check_circle_rounded;
      case MsgType.info:      return Icons.info_rounded;
      case MsgType.unknown:   return Icons.data_object_rounded;
    }
  }
}

MsgType _resolveType(String t) {
  switch (t.trim()) {
    case '1': return MsgType.discovery;
    case '2': return MsgType.data;
    case '3': return MsgType.ack;
    case '4': return MsgType.info;
    default:  return MsgType.unknown;
  }
}

class ParsedMsg {
  final DateTime at;
  final String src;    // immediate sender
  final String dest;
  final String origin; // original creator
  final int rssi;
  final int msgId;
  final int ttl;
  final MsgType type;
  final String data;
  final bool forwarded;
  final List<String> peers; // for INFO messages

  ParsedMsg({
    required this.at,
    required this.src,
    required this.dest,
    required this.origin,
    required this.rssi,
    required this.msgId,
    required this.ttl,
    required this.type,
    required this.data,
    required this.forwarded,
    this.peers = const [],
  });

  static String shortMac(String mac) =>
      mac.length >= 4 ? mac.substring(mac.length - 4).toUpperCase() : mac.toUpperCase();

  String get srcShort    => shortMac(src);
  String get destShort   => shortMac(dest);
  String get originShort => shortMac(origin);

  bool get isForwarded => src != origin;

  String get timeLabel {
    final h  = at.hour.toString().padLeft(2,'0');
    final mi = at.minute.toString().padLeft(2,'0');
    final s  = at.second.toString().padLeft(2,'0');
    final ms = at.millisecond.toString().padLeft(3,'0');
    return '$h:$mi:$s.$ms';
  }

  Color get rssiColor {
    if (rssi >= -60) return AppTheme.green;
    if (rssi >= -75) return AppTheme.yellow;
    return AppTheme.fire;
  }
}

// ─────────────────────────────────────────────────────────────
//  MESH TOPOLOGY MODEL
// ─────────────────────────────────────────────────────────────

class MeshNode {
  final String mac;
  final Color color;
  int messageCount = 0;
  int lastRssi = 0;
  DateTime lastSeen = DateTime.now();
  Set<String> connectedPeers = {};

  MeshNode({required this.mac, required this.color});

  String get shortMac => ParsedMsg.shortMac(mac);
  bool get isAlive => DateTime.now().difference(lastSeen).inSeconds < 30;
}

// ─────────────────────────────────────────────────────────────
//  MAIN HOME
// ─────────────────────────────────────────────────────────────

class FireMeshHome extends StatefulWidget {
  const FireMeshHome({super.key});

  @override
  State<FireMeshHome> createState() => _FireMeshHomeState();
}

class _FireMeshHomeState extends State<FireMeshHome> with TickerProviderStateMixin {
  // USB
  UsbPort? _port;
  StreamSubscription<UsbEvent>? _usbSub;
  String _buffer = '';
  bool _isConnected = false;
  String? _connectedDeviceName;

  // Data
  final List<ParsedMsg> _logs = [];
  final Map<String, MeshNode> _nodes = {};
  final ScrollController _scroll = ScrollController();

  // Filters
  MsgType? _filterType;
  String? _selectedNode;

  // UI state
  int _currentTab = 0; // 0=feed, 1=topology, 2=nodes

  // Animations
  late AnimationController _pulseCtrl;
  late AnimationController _alarmCtrl;
  late Animation<double> _alarmAnim;
  late AnimationController _connectCtrl;
  Animation<double>? _connectAnim;

  bool _alarmActive = false;
  int _alarmCount = 0;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 2))..repeat();
    _alarmCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 700));
    _alarmAnim = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _alarmCtrl, curve: Curves.easeInOut));
    _connectCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 400));
    _connectAnim = CurvedAnimation(parent: _connectCtrl, curve: Curves.easeOut);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initUsb();
      _listenUsbEvents();
    });
  }

  // ── USB ──────────────────────────────────────────────────

  Future<void> _initUsb() async {
    final devices = await UsbSerial.listDevices();
    if (devices.isNotEmpty) await _connect(devices.first);
  }

  void _listenUsbEvents() {
    final stream = UsbSerial.usbEventStream;
    if (stream == null) return;
    _usbSub = stream.listen((UsbEvent event) async {
      if (event.event == UsbEvent.ACTION_USB_ATTACHED && event.device != null) {
        await _connect(event.device!);
      } else if (event.event == UsbEvent.ACTION_USB_DETACHED) {
        _disconnect();
      }
    });
  }

  Future<void> _connect(UsbDevice device) async {
    _disconnect();
    _port = await device.create();
    if (!await _port!.open()) return;
    await _port!.setDTR(true);
    await _port!.setRTS(true);
    await _port!.setPortParameters(
      115200, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);

    _port!.inputStream!.listen(
      (Uint8List data) {
        _buffer += String.fromCharCodes(data);
        while (_buffer.contains('\n')) {
          final idx  = _buffer.indexOf('\n');
          final line = _buffer.substring(0, idx).trim();
          _buffer    = _buffer.substring(idx + 1);
          if (line.isNotEmpty) _parseRaw(line);
        }
      },
      onDone: _disconnect,
      onError: (_) => _disconnect(),
    );

    setState(() {
      _isConnected = true;
      _connectedDeviceName = device.manufacturerName ?? device.productName ?? 'USB Device';
    });
    _connectCtrl.forward(from: 0);
  }

  void _disconnect() {
    _port?.close();
    _port = null;
    if (mounted) setState(() { _isConnected = false; _connectedDeviceName = null; });
  }

  // ── PARSE ────────────────────────────────────────────────

  void _parseRaw(String line) {
    final parts = line.split(';');
    if (parts.length < 7) return;

    final type   = _resolveType(parts[6]);
    final src    = parts[0].trim().toUpperCase();
    final dest   = parts[1].trim().toUpperCase();
    final origin = parts[2].trim().toUpperCase();
    final rssi   = int.tryParse(parts[3].trim()) ?? 0;
    final msgId  = int.tryParse(parts[4].trim()) ?? 0;
    final ttl    = int.tryParse(parts[5].trim()) ?? 0;

    String data = '';
    List<String> peers = [];

    if (parts.length > 7) {
      if (type == MsgType.info) {
        // INFO data field is comma-separated MACs
        peers = parts[7].trim().split(',').map((m) => m.trim().toUpperCase()).toList();
        data  = '${peers.length} peers';
      } else {
        data = parts[7].trim();
      }
    }

    final msg = ParsedMsg(
      at: DateTime.now(),
      src: src, dest: dest, origin: origin,
      rssi: rssi, msgId: msgId, ttl: ttl,
      type: type, data: data,
      forwarded: src != origin,
      peers: peers,
    );

    setState(() {
      _logs.add(msg);
      _upsertNode(src, rssi: rssi, peers: type == MsgType.info ? peers : null);
      // Also register origin if different
      if (origin != src) _upsertNode(origin);
      // Register peers from info
      for (final p in peers) _upsertNode(p);

      if (type == MsgType.data && data.toLowerCase().contains('alarm')) {
        _alarmCount++;
        _alarmActive = true;
        _alarmCtrl.repeat(reverse: true);
      }
    });

    _scrollToBottom();
  }

  void _upsertNode(String mac, {int? rssi, List<String>? peers}) {
    if (!_nodes.containsKey(mac)) {
      _nodes[mac] = MeshNode(
        mac: mac,
        color: AppTheme.devicePalette[_nodes.length % AppTheme.devicePalette.length],
      );
    }
    final node = _nodes[mac]!;
    node.messageCount++;
    node.lastSeen = DateTime.now();
    if (rssi != null) node.lastRssi = rssi;
    if (peers != null) {
      node.connectedPeers = peers.toSet();
    }
  }

  void _clearLogs() => setState(() {
    _logs.clear();
    _alarmCount = 0;
    _alarmActive = false;
    _alarmCtrl.stop();
    _alarmCtrl.reset();
  });

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  List<ParsedMsg> get _filtered {
    var list = _selectedNode != null
        ? _logs.where((l) => l.src == _selectedNode || l.origin == _selectedNode).toList()
        : List<ParsedMsg>.from(_logs);
    if (_filterType != null) list = list.where((l) => l.type == _filterType).toList();
    return list;
  }

  @override
  void dispose() {
    _usbSub?.cancel();
    _port?.close();
    _pulseCtrl.dispose();
    _alarmCtrl.dispose();
    _connectCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ── BUILD ────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: Column(children: [
        _buildTopBar(),
        Expanded(child: Row(children: [
          _buildSidebar(),
          Expanded(child: Column(children: [
            _buildTabBar(),
            Expanded(child: _buildContent()),
          ])),
        ])),
        _buildStatusBar(),
      ]),
    );
  }

  // ── TOP BAR ──────────────────────────────────────────────

  Widget _buildTopBar() {
    return AnimatedBuilder(
      animation: _alarmAnim,
      builder: (_, __) {
        final alarmBg = _alarmActive
            ? Color.lerp(const Color(0xFF120608), const Color(0xFF2A0810), _alarmAnim.value)!
            : AppTheme.surface;

        return Container(
          decoration: BoxDecoration(
            color: alarmBg,
            border: Border(bottom: BorderSide(color: Color(0xFF1E2435), width: 1)),
            boxShadow: _alarmActive ? [
              BoxShadow(color: AppTheme.fire.withOpacity(0.15 * _alarmAnim.value), blurRadius: 20, offset: const Offset(0, 4)),
            ] : null,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          child: Row(children: [
            // Logo
            Container(
              width: 42, height: 42,
              decoration: BoxDecoration(
                gradient: RadialGradient(colors: [AppTheme.fire.withOpacity(0.3), Colors.transparent]),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.fire.withOpacity(0.5), width: 1.5),
              ),
              child: const Icon(Icons.local_fire_department_rounded, color: AppTheme.fire, size: 22),
            ),
            const SizedBox(width: 14),
            Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              const Text('FIREMESH CENTRAL',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppTheme.textPri, letterSpacing: 3)),
              Text('ESP-NOW IoT Mesh Monitor',
                style: TextStyle(fontSize: 10, color: AppTheme.textSec, letterSpacing: 1)),
            ]),

            const Spacer(),

            // Alarm banner
            if (_alarmActive) ...[
              AnimatedBuilder(
                animation: _alarmAnim,
                builder: (_, __) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: Color.lerp(AppTheme.fire.withOpacity(0.1), AppTheme.fire.withOpacity(0.3), _alarmAnim.value),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.fire.withOpacity(0.7 + 0.3 * _alarmAnim.value), width: 1.5),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.warning_amber_rounded, color: AppTheme.fire, size: 18),
                    const SizedBox(width: 10),
                    Text('$_alarmCount FIRE ALARM${_alarmCount != 1 ? "S" : ""} ACTIVE',
                      style: const TextStyle(color: AppTheme.fire, fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 2)),
                    const SizedBox(width: 14),
                    GestureDetector(
                      onTap: () => setState(() { _alarmActive = false; _alarmCtrl.stop(); _alarmCtrl.reset(); }),
                      child: const Icon(Icons.close_rounded, color: AppTheme.fire, size: 16),
                    ),
                  ]),
                ),
              ),
              const SizedBox(width: 14),
            ],

            // Stats
            _StatChip(label: 'PACKETS', value: '${_logs.length}', color: AppTheme.blue),
            const SizedBox(width: 8),
            _StatChip(label: 'NODES', value: '${_nodes.length}', color: AppTheme.cyan),
            const SizedBox(width: 14),

            // Connection status
            _ConnectionBadge(
              isConnected: _isConnected,
              deviceName: _connectedDeviceName,
              pulseAnim: _pulseCtrl,
            ),
            const SizedBox(width: 12),

            // Clear
            _IconBtn(icon: Icons.delete_sweep_rounded, tooltip: 'Clear logs', onTap: _clearLogs),
          ]),
        );
      },
    );
  }

  // ── SIDEBAR ──────────────────────────────────────────────

  Widget _buildSidebar() {
    final nodeList = _nodes.values.toList();
    return Container(
      width: 200,
      decoration: BoxDecoration(
        color: AppTheme.surface,
        border: Border(right: BorderSide(color: AppTheme.border, width: 1)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Section header
        _SidebarHeader(label: 'MESH NODES', trailing: '${_nodes.length}'),

        // Node list
        Expanded(
          child: nodeList.isEmpty
              ? _EmptyState(icon: Icons.device_hub_rounded, label: 'Awaiting nodes...')
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                  itemCount: nodeList.length,
                  itemBuilder: (_, i) {
                    final node = nodeList[i];
                    final isSelected = _selectedNode == node.mac;
                    return _NodeTile(
                      node: node,
                      isSelected: isSelected,
                      pulseCtrl: _pulseCtrl,
                      onTap: () => setState(() {
                        _selectedNode = isSelected ? null : node.mac;
                      }),
                    );
                  },
                ),
        ),

        // Topology mini-map pinned at bottom
        Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: AppTheme.border, width: 1)),
          ),
          padding: const EdgeInsets.all(10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            _SectionLabel('TOPOLOGY MAP'),
            const SizedBox(height: 8),
            SizedBox(
              height: 110,
              child: _MiniTopologyMap(nodes: _nodes, pulseCtrl: _pulseCtrl),
            ),
          ]),
        ),
      ]),
    );
  }

  // ── TAB BAR ──────────────────────────────────────────────

  Widget _buildTabBar() {
    final tabs = ['PACKET FEED', 'MESH TOPOLOGY', 'NODE DETAIL'];
    final icons = [Icons.stream_rounded, Icons.hub_rounded, Icons.developer_board_rounded];

    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surface,
        border: Border(bottom: BorderSide(color: AppTheme.border, width: 1)),
      ),
      child: Row(children: [
        // Tabs
        ...List.generate(tabs.length, (i) {
          final active = _currentTab == i;
          return GestureDetector(
            onTap: () => setState(() => _currentTab = i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: active ? AppTheme.fire : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icons[i], size: 14, color: active ? AppTheme.fire : AppTheme.textSec),
                const SizedBox(width: 7),
                Text(tabs[i],
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? AppTheme.textPri : AppTheme.textSec,
                    letterSpacing: 1.5,
                  )),
              ]),
            ),
          );
        }),

        const Spacer(),

        // Filter bar (only on feed tab)
        if (_currentTab == 0) _buildFilterChips(),
        const SizedBox(width: 12),
      ]),
    );
  }

  Widget _buildFilterChips() {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text('FILTER:', style: TextStyle(fontSize: 9, color: AppTheme.textSec, letterSpacing: 1.5)),
      const SizedBox(width: 8),
      ...MsgType.values.map((t) {
        final count = _logs.where((l) => l.type == t).length;
        if (count == 0) return const SizedBox.shrink();
        final sel = _filterType == t;
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: GestureDetector(
            onTap: () => setState(() => _filterType = sel ? null : t),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: sel ? t.color.withOpacity(0.2) : AppTheme.card,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: sel ? t.color : AppTheme.border),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(t.icon, size: 10, color: sel ? t.color : AppTheme.textSec),
                const SizedBox(width: 4),
                Text(t.label, style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: sel ? t.color : AppTheme.textSec, letterSpacing: 0.8)),
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  decoration: BoxDecoration(color: sel ? t.color.withOpacity(0.3) : AppTheme.border, borderRadius: BorderRadius.circular(8)),
                  child: Text('$count', style: TextStyle(fontSize: 8, fontWeight: FontWeight.w800, color: sel ? t.color : AppTheme.textSec)),
                ),
              ]),
            ),
          ),
        );
      }),
    ]);
  }

  // ── CONTENT ──────────────────────────────────────────────

  Widget _buildContent() {
    switch (_currentTab) {
      case 0: return _PacketFeed(logs: _filtered, nodes: _nodes, scrollCtrl: _scroll);
      case 1: return _TopologyView(nodes: _nodes, logs: _logs, pulseCtrl: _pulseCtrl);
      case 2: return _NodeDetailView(nodes: _nodes, logs: _logs, selectedNode: _selectedNode, onSelect: (m) => setState(() => _selectedNode = m));
      default: return const SizedBox.shrink();
    }
  }

  // ── STATUS BAR ───────────────────────────────────────────

  Widget _buildStatusBar() {
    final alarms    = _logs.where((l) => l.data.toLowerCase().contains('alarm')).length;
    final acks      = _logs.where((l) => l.type == MsgType.ack).length;
    final forwarded = _logs.where((l) => l.forwarded).length;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        border: Border(top: BorderSide(color: AppTheme.border, width: 1)),
      ),
      child: Row(children: [
        _StatusDot(label: 'ALARMS', value: '$alarms', color: AppTheme.fire),
        const SizedBox(width: 20),
        _StatusDot(label: 'ACK', value: '$acks', color: AppTheme.green),
        const SizedBox(width: 20),
        _StatusDot(label: 'FWD', value: '$forwarded', color: AppTheme.purple),
        const SizedBox(width: 20),
        _StatusDot(label: 'NODES', value: '${_nodes.length}', color: AppTheme.cyan),
        const Spacer(),
        if (_selectedNode != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: (_nodes[_selectedNode]?.color ?? AppTheme.blue).withOpacity(0.1),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: (_nodes[_selectedNode]?.color ?? AppTheme.blue).withOpacity(0.4)),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.filter_alt_rounded, size: 10, color: _nodes[_selectedNode]?.color ?? AppTheme.blue),
              const SizedBox(width: 5),
              Text('FILTERED: ${ParsedMsg.shortMac(_selectedNode!)}',
                style: TextStyle(fontSize: 9, color: _nodes[_selectedNode]?.color ?? AppTheme.blue, fontWeight: FontWeight.w700, letterSpacing: 1)),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => setState(() => _selectedNode = null),
                child: Icon(Icons.close_rounded, size: 10, color: _nodes[_selectedNode]?.color ?? AppTheme.blue),
              ),
            ]),
          ),
          const SizedBox(width: 12),
        ],
        Text('ESP-NOW MESH  •  115200 BAUD  •  ${_isConnected ? "LIVE" : "OFFLINE"}',
          style: const TextStyle(fontSize: 9, letterSpacing: 1.5, color: AppTheme.textMuted)),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────
//  CONNECTION BADGE
// ─────────────────────────────────────────────────────────────

class _ConnectionBadge extends StatelessWidget {
  final bool isConnected;
  final String? deviceName;
  final AnimationController pulseAnim;

  const _ConnectionBadge({
    required this.isConnected,
    required this.deviceName,
    required this.pulseAnim,
  });

  @override
  Widget build(BuildContext context) {
    final color = isConnected ? AppTheme.green : AppTheme.fire;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.35), width: 1.5),
        boxShadow: isConnected ? [
          BoxShadow(color: color.withOpacity(0.12), blurRadius: 12),
        ] : null,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (isConnected)
          AnimatedBuilder(
            animation: pulseAnim,
            builder: (_, __) => Stack(alignment: Alignment.center, children: [
              Container(
                width: 16, height: 16,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color.withOpacity(0.2 * (1 - pulseAnim.value)),
                ),
              ),
              Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
            ]),
          )
        else
          Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
        const SizedBox(width: 9),
        Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(isConnected ? 'USB LIVE' : 'OFFLINE',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 2, color: color)),
          if (isConnected && deviceName != null)
            Text(deviceName!, style: const TextStyle(fontSize: 9, color: AppTheme.textSec)),
        ]),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────
//  NODE TILE
// ─────────────────────────────────────────────────────────────

class _NodeTile extends StatelessWidget {
  final MeshNode node;
  final bool isSelected;
  final AnimationController pulseCtrl;
  final VoidCallback onTap;

  const _NodeTile({
    required this.node,
    required this.isSelected,
    required this.pulseCtrl,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        margin: const EdgeInsets.symmetric(vertical: 2),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: isSelected ? node.color.withOpacity(0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: isSelected ? node.color.withOpacity(0.5) : Colors.transparent),
        ),
        child: Row(children: [
          AnimatedBuilder(
            animation: pulseCtrl,
            builder: (_, __) => Stack(alignment: Alignment.center, children: [
              Container(
                width: 22, height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: node.color.withOpacity(0.15 * (1 - pulseCtrl.value)),
                ),
              ),
              Container(
                width: 9, height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: node.color,
                  boxShadow: [BoxShadow(color: node.color.withOpacity(0.6), blurRadius: 8)],
                ),
              ),
            ]),
          ),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(node.shortMac,
              style: TextStyle(fontSize: 12, fontFamily: 'monospace', fontWeight: FontWeight.w700,
                color: isSelected ? node.color : AppTheme.textPri)),
            Row(children: [
              Text('${node.messageCount} pkts', style: const TextStyle(fontSize: 9, color: AppTheme.textSec)),
              if (node.connectedPeers.isNotEmpty) ...[
                const Text('  •  ', style: TextStyle(fontSize: 9, color: AppTheme.textSec)),
                Text('${node.connectedPeers.length} peers', style: TextStyle(fontSize: 9, color: node.color.withOpacity(0.7))),
              ],
            ]),
          ])),
          // RSSI mini indicator
          _RssiBar(rssi: node.lastRssi, compact: true),
        ]),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
//  MINI TOPOLOGY MAP (sidebar)
// ─────────────────────────────────────────────────────────────

class _MiniTopologyMap extends StatelessWidget {
  final Map<String, MeshNode> nodes;
  final AnimationController pulseCtrl;

  const _MiniTopologyMap({required this.nodes, required this.pulseCtrl});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: pulseCtrl,
      builder: (_, __) => Container(
        decoration: BoxDecoration(
          color: AppTheme.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppTheme.border),
        ),
        child: CustomPaint(
          painter: _MiniMeshPainter(nodes.values.toList(), pulseCtrl.value),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _MiniMeshPainter extends CustomPainter {
  final List<MeshNode> nodes;
  final double pulse;

  _MiniMeshPainter(this.nodes, this.pulse);

  @override
  void paint(Canvas canvas, Size size) {
    if (nodes.isEmpty) return;
    final rng = Random(42);

    final positions = <String, Offset>{};
    for (final node in nodes) {
      final x = 14.0 + rng.nextDouble() * (size.width - 28);
      final y = 10.0 + rng.nextDouble() * (size.height - 20);
      positions[node.mac] = Offset(x, y);
    }

    // Draw edges
    for (final node in nodes) {
      final from = positions[node.mac];
      if (from == null) continue;
      for (final peer in node.connectedPeers) {
        final to = positions[peer];
        if (to == null) continue;
        canvas.drawLine(from, to,
          Paint()..color = AppTheme.border..strokeWidth = 1..style = PaintingStyle.stroke);
      }
    }

    // Draw nodes
    for (final node in nodes) {
      final pos = positions[node.mac];
      if (pos == null) continue;
      // Pulse ring
      canvas.drawCircle(pos, 8 * pulse,
        Paint()..color = node.color.withOpacity(0.15 * (1 - pulse)));
      canvas.drawCircle(pos, 4,
        Paint()..color = node.color
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
      canvas.drawCircle(pos, 3, Paint()..color = node.color);
    }
  }

  @override
  bool shouldRepaint(_MiniMeshPainter old) => old.pulse != pulse || old.nodes != nodes;
}

// ─────────────────────────────────────────────────────────────
//  PACKET FEED TAB
// ─────────────────────────────────────────────────────────────

class _PacketFeed extends StatelessWidget {
  final List<ParsedMsg> logs;
  final Map<String, MeshNode> nodes;
  final ScrollController scrollCtrl;

  const _PacketFeed({required this.logs, required this.nodes, required this.scrollCtrl});

  @override
  Widget build(BuildContext context) {
    if (logs.isEmpty) {
      return _EmptyState(icon: Icons.sensors_rounded, label: 'AWAITING MESH PACKETS');
    }

    return ListView.builder(
      controller: scrollCtrl,
      itemCount: logs.length,
      padding: const EdgeInsets.all(12),
      itemBuilder: (_, i) {
        final msg = logs[i];
        final node = nodes[msg.src];
        final color = node?.color ?? AppTheme.textSec;
        return _PacketRow(msg: msg, srcColor: color, isLatest: i == logs.length - 1);
      },
    );
  }
}

class _PacketRow extends StatelessWidget {
  final ParsedMsg msg;
  final Color srcColor;
  final bool isLatest;

  const _PacketRow({required this.msg, required this.srcColor, required this.isLatest});

  @override
  Widget build(BuildContext context) {
    final isAlarm = msg.data.toLowerCase().contains('alarm');

    return Container(
      margin: const EdgeInsets.only(bottom: 3),
      decoration: BoxDecoration(
        color: isAlarm ? AppTheme.fire.withOpacity(0.07) : AppTheme.card,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: isAlarm
              ? AppTheme.fire.withOpacity(0.4)
              : (isLatest ? srcColor.withOpacity(0.25) : AppTheme.border),
          width: 1,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: IntrinsicHeight(
          child: Row(children: [
            // Left accent bar
            Container(width: 3, color: srcColor),

            // Content
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  // Timestamp
                  SizedBox(
                    width: 92,
                    child: Text(msg.timeLabel,
                      style: const TextStyle(fontSize: 10, color: AppTheme.textSec)),
                  ),

                  // Type badge
                  _TypeBadge(type: msg.type),
                  const SizedBox(width: 12),

                  // MAC flow: origin → (src) → dest
                  _MacFlow(msg: msg, srcColor: srcColor),
                  const SizedBox(width: 12),

                  // RSSI
                  _RssiBar(rssi: msg.rssi),
                  const SizedBox(width: 12),

                  // ID + TTL
                  Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text('ID ${msg.msgId}', style: const TextStyle(fontSize: 10, color: AppTheme.textSec)),
                    Text('TTL ${msg.ttl}', style: const TextStyle(fontSize: 10, color: AppTheme.textMuted)),
                  ]),
                  const SizedBox(width: 12),

                  // Data / peers
                  if (msg.data.isNotEmpty)
                    Expanded(
                      child: msg.type == MsgType.info
                          ? _PeersInline(peers: msg.peers)
                          : Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1A1E2A),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text('"${msg.data}"',
                                style: TextStyle(fontSize: 11, color: AppTheme.textPri.withOpacity(0.75)),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                    ),

                  const SizedBox(width: 8),

                  // Forwarded badge
                  if (msg.isForwarded)
                    _Badge(label: 'FWD', color: AppTheme.purple),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _PeersInline extends StatelessWidget {
  final List<String> peers;
  const _PeersInline({required this.peers});

  @override
  Widget build(BuildContext context) {
    return Wrap(spacing: 4, runSpacing: 4, children: [
      ...peers.map((p) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: AppTheme.yellow.withOpacity(0.1),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: AppTheme.yellow.withOpacity(0.3)),
        ),
        child: Text(ParsedMsg.shortMac(p),
          style: const TextStyle(fontSize: 9, color: AppTheme.yellow, fontWeight: FontWeight.w700)),
      )),
    ]);
  }
}

// ─────────────────────────────────────────────────────────────
//  TOPOLOGY VIEW TAB (full screen)
// ─────────────────────────────────────────────────────────────

class _TopologyView extends StatelessWidget {
  final Map<String, MeshNode> nodes;
  final List<ParsedMsg> logs;
  final AnimationController pulseCtrl;

  const _TopologyView({required this.nodes, required this.logs, required this.pulseCtrl});

  @override
  Widget build(BuildContext context) {
    if (nodes.isEmpty) {
      return _EmptyState(icon: Icons.hub_rounded, label: 'NO NODES DISCOVERED YET');
    }

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Stats row
        Row(children: [
          _InfoCard(label: 'Total Nodes', value: '${nodes.length}', icon: Icons.device_hub_rounded, color: AppTheme.cyan),
          const SizedBox(width: 12),
          _InfoCard(
            label: 'Total Connections',
            value: '${nodes.values.fold<int>(0, (a, n) => a + n.connectedPeers.length)}',
            icon: Icons.share_rounded,
            color: AppTheme.blue,
          ),
          const SizedBox(width: 12),
          _InfoCard(
            label: 'Avg Packets/Node',
            value: nodes.isEmpty ? '0' : (logs.length / nodes.length).toStringAsFixed(1),
            icon: Icons.bar_chart_rounded,
            color: AppTheme.green,
          ),
          const SizedBox(width: 12),
          _InfoCard(
            label: 'Forwarded',
            value: '${logs.where((l) => l.isForwarded).length}',
            icon: Icons.alt_route_rounded,
            color: AppTheme.purple,
          ),
        ]),

        const SizedBox(height: 16),

        // Full topology map
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: AppTheme.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.border),
            ),
            child: AnimatedBuilder(
              animation: pulseCtrl,
              builder: (_, __) => ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: CustomPaint(
                  painter: _FullTopologyPainter(nodes.values.toList(), pulseCtrl.value),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class _FullTopologyPainter extends CustomPainter {
  final List<MeshNode> nodes;
  final double pulse;

  _FullTopologyPainter(this.nodes, this.pulse);

  @override
  void paint(Canvas canvas, Size size) {
    if (nodes.isEmpty) return;

    // Compute positions in a circle or force-layout approximation
    final positions = <String, Offset>{};
    final cx = size.width / 2;
    final cy = size.height / 2;
    final r  = min(size.width, size.height) * 0.35;

    // Central node heuristic: node with most connections
    final sorted = [...nodes]..sort((a, b) => b.connectedPeers.length.compareTo(a.connectedPeers.length));

    if (sorted.length == 1) {
      positions[sorted.first.mac] = Offset(cx, cy);
    } else {
      // Place the most connected at center if it has peers
      for (int i = 0; i < sorted.length; i++) {
        final angle = (2 * pi * i / sorted.length) - pi / 2;
        final nodeR  = i == 0 && sorted.first.connectedPeers.length > 1 ? r * 0.4 : r;
        positions[sorted[i].mac] = Offset(
          cx + nodeR * cos(angle),
          cy + nodeR * sin(angle),
        );
      }
    }

    final linePaint = Paint()..strokeWidth = 1.5..style = PaintingStyle.stroke;
    final glowPaint = Paint()..strokeWidth = 4..style = PaintingStyle.stroke;

    // Draw edges
    final drawn = <String>{};
    for (final node in nodes) {
      final from = positions[node.mac];
      if (from == null) continue;
      for (final peer in node.connectedPeers) {
        final edgeKey = [node.mac, peer].toList()..sort();
        final key = edgeKey.join('-');
        if (drawn.contains(key)) continue;
        drawn.add(key);

        final to = positions[peer];
        if (to == null) continue;

        // Glow
        glowPaint.color = node.color.withOpacity(0.04 + 0.04 * pulse);
        canvas.drawLine(from, to, glowPaint);

        // Line
        linePaint.color = node.color.withOpacity(0.25);
        canvas.drawLine(from, to, linePaint);

        // Data flow dot
        final t = pulse;
        final dotPos = Offset.lerp(from, to, t)!;
        canvas.drawCircle(dotPos, 2.5,
          Paint()..color = node.color.withOpacity(0.8 * (1 - (t - 0.5).abs() * 2).clamp(0, 1)));
      }
    }

    // Draw nodes
    for (final node in nodes) {
      final pos = positions[node.mac];
      if (pos == null) continue;

      // Background glow ring
      canvas.drawCircle(pos, 28 + 8 * pulse,
        Paint()..color = node.color.withOpacity(0.05 * (1 - pulse)));

      // Outer ring
      canvas.drawCircle(pos, 20,
        Paint()..color = AppTheme.card..style = PaintingStyle.fill);
      canvas.drawCircle(pos, 20,
        Paint()..color = node.color.withOpacity(0.4)..style = PaintingStyle.stroke..strokeWidth = 1.5);

      // Inner dot with glow
      canvas.drawCircle(pos, 10,
        Paint()..color = node.color.withOpacity(0.25));
      canvas.drawCircle(pos, 6,
        Paint()..color = node.color
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
      canvas.drawCircle(pos, 5, Paint()..color = node.color);

      // Peer count badge
      if (node.connectedPeers.isNotEmpty) {
        final bpos = pos + const Offset(14, -14);
        canvas.drawCircle(bpos, 9, Paint()..color = AppTheme.bg);
        canvas.drawCircle(bpos, 9,
          Paint()..color = node.color..style = PaintingStyle.stroke..strokeWidth = 1.5);
        final tp = TextPainter(
          text: TextSpan(text: '${node.connectedPeers.length}',
            style: TextStyle(color: node.color, fontSize: 8, fontWeight: FontWeight.w800)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, bpos - Offset(tp.width / 2, tp.height / 2));
      }

      // MAC label
      final label = node.shortMac;
      final tp = TextPainter(
        text: TextSpan(text: label,
          style: TextStyle(color: node.color, fontSize: 10, fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, pos + Offset(-tp.width / 2, 24));

      // Packet count sub-label
      final sub = TextPainter(
        text: TextSpan(text: '${node.messageCount} pkts',
          style: const TextStyle(color: AppTheme.textSec, fontSize: 8)),
        textDirection: TextDirection.ltr,
      )..layout();
      sub.paint(canvas, pos + Offset(-sub.width / 2, 36));
    }
  }

  @override
  bool shouldRepaint(_FullTopologyPainter old) => old.pulse != pulse || old.nodes.length != nodes.length;
}

// ─────────────────────────────────────────────────────────────
//  NODE DETAIL TAB
// ─────────────────────────────────────────────────────────────

class _NodeDetailView extends StatelessWidget {
  final Map<String, MeshNode> nodes;
  final List<ParsedMsg> logs;
  final String? selectedNode;
  final ValueChanged<String> onSelect;

  const _NodeDetailView({
    required this.nodes,
    required this.logs,
    required this.selectedNode,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    if (nodes.isEmpty) {
      return _EmptyState(icon: Icons.developer_board_rounded, label: 'NO NODES DISCOVERED');
    }

    return Row(children: [
      // Node list
      Container(
        width: 220,
        decoration: BoxDecoration(border: Border(right: BorderSide(color: AppTheme.border))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _SidebarHeader(label: 'SELECT NODE', trailing: '${nodes.length}'),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(8),
              children: nodes.values.map((node) {
                final isSel = selectedNode == node.mac;
                return GestureDetector(
                  onTap: () => onSelect(node.mac),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: isSel ? node.color.withOpacity(0.12) : AppTheme.card,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: isSel ? node.color.withOpacity(0.5) : AppTheme.border),
                    ),
                    child: Row(children: [
                      Container(width: 10, height: 10,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: node.color,
                          boxShadow: [BoxShadow(color: node.color.withOpacity(0.5), blurRadius: 6)])),
                      const SizedBox(width: 10),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(node.shortMac, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: isSel ? node.color : AppTheme.textPri)),
                        Text(node.mac, style: const TextStyle(fontSize: 9, color: AppTheme.textSec)),
                      ])),
                      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text('${node.messageCount}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: node.color)),
                        const Text('pkts', style: TextStyle(fontSize: 9, color: AppTheme.textSec)),
                      ]),
                    ]),
                  ),
                );
              }).toList(),
            ),
          ),
        ]),
      ),

      // Node detail
      Expanded(
        child: selectedNode == null
            ? _EmptyState(icon: Icons.touch_app_rounded, label: 'SELECT A NODE TO VIEW DETAILS')
            : _NodeDetail(node: nodes[selectedNode]!, logs: logs),
      ),
    ]);
  }
}

class _NodeDetail extends StatelessWidget {
  final MeshNode node;
  final List<ParsedMsg> logs;

  const _NodeDetail({required this.node, required this.logs});

  @override
  Widget build(BuildContext context) {
    final nodeLogs = logs.where((l) => l.src == node.mac || l.origin == node.mac).toList();
    final sentAsOrigin = logs.where((l) => l.origin == node.mac).length;
    final forwarded = logs.where((l) => l.src == node.mac && l.isForwarded).length;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Header
        Row(children: [
          Container(
            width: 50, height: 50,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: node.color.withOpacity(0.15),
              border: Border.all(color: node.color.withOpacity(0.5), width: 2),
              boxShadow: [BoxShadow(color: node.color.withOpacity(0.3), blurRadius: 20)],
            ),
            child: Center(child: Text(node.shortMac,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: node.color))),
          ),
          const SizedBox(width: 16),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(node.mac, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppTheme.textPri)),
            Text('Last seen: ${_timeAgo(node.lastSeen)}',
              style: const TextStyle(fontSize: 11, color: AppTheme.textSec)),
          ]),
        ]),

        const SizedBox(height: 20),

        // Stats grid
        Row(children: [
          Expanded(child: _InfoCard(label: 'Packets', value: '${node.messageCount}', icon: Icons.inbox_rounded, color: node.color)),
          const SizedBox(width: 10),
          Expanded(child: _InfoCard(label: 'Originated', value: '$sentAsOrigin', icon: Icons.send_rounded, color: AppTheme.blue)),
          const SizedBox(width: 10),
          Expanded(child: _InfoCard(label: 'Forwarded', value: '$forwarded', icon: Icons.alt_route_rounded, color: AppTheme.purple)),
          const SizedBox(width: 10),
          Expanded(child: _InfoCard(label: 'Last RSSI', value: '${node.lastRssi} dBm', icon: Icons.signal_cellular_alt_rounded,
            color: node.lastRssi >= -60 ? AppTheme.green : node.lastRssi >= -75 ? AppTheme.yellow : AppTheme.fire)),
        ]),

        const SizedBox(height: 20),

        // Connected peers
        if (node.connectedPeers.isNotEmpty) ...[
          _SectionLabel('CONNECTED PEERS (${node.connectedPeers.length})'),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: node.connectedPeers.map((peer) =>
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.card,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.border),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 8, height: 8,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: AppTheme.cyan.withOpacity(0.8))),
                const SizedBox(width: 8),
                Text(ParsedMsg.shortMac(peer), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppTheme.textPri)),
                const SizedBox(width: 4),
                Text(peer, style: const TextStyle(fontSize: 9, color: AppTheme.textSec)),
              ]),
            ),
          ).toList()),
          const SizedBox(height: 20),
        ],

        // Recent packets
        _SectionLabel('RECENT PACKETS'),
        const SizedBox(height: 10),
        ...nodeLogs.reversed.take(20).map((msg) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppTheme.card,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppTheme.border),
            ),
            child: Row(children: [
              _TypeBadge(type: msg.type),
              const SizedBox(width: 10),
              Text(msg.timeLabel, style: const TextStyle(fontSize: 10, color: AppTheme.textSec)),
              const SizedBox(width: 10),
              Text('${msg.srcShort} → ${msg.destShort}',
                style: const TextStyle(fontSize: 10, fontFamily: 'monospace', color: AppTheme.textPri)),
              const SizedBox(width: 10),
              _RssiBar(rssi: msg.rssi, compact: true),
              const Spacer(),
              if (msg.data.isNotEmpty)
                Text('"${msg.data}"', style: TextStyle(fontSize: 10, color: AppTheme.textPri.withOpacity(0.6)),
                  overflow: TextOverflow.ellipsis),
            ]),
          ),
        )),
      ]),
    );
  }

  String _timeAgo(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return '${diff.inSeconds}s ago';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    return '${diff.inHours}h ago';
  }
}

// ─────────────────────────────────────────────────────────────
//  SMALL WIDGETS
// ─────────────────────────────────────────────────────────────

class _TypeBadge extends StatelessWidget {
  final MsgType type;
  const _TypeBadge({required this.type});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: type.color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: type.color.withOpacity(0.4)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(type.icon, size: 10, color: type.color),
        const SizedBox(width: 4),
        Text(type.label, style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: type.color, letterSpacing: 0.8)),
      ]),
    );
  }
}

class _MacFlow extends StatelessWidget {
  final ParsedMsg msg;
  final Color srcColor;

  const _MacFlow({required this.msg, required this.srcColor});

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      // If forwarded, show origin → src → dest
      if (msg.isForwarded) ...[
        _MacChip(mac: msg.originShort, color: AppTheme.textSec, label: 'ORG'),
        const Padding(padding: EdgeInsets.symmetric(horizontal: 4),
          child: Icon(Icons.arrow_right_rounded, size: 14, color: AppTheme.textMuted)),
      ],
      _MacChip(mac: msg.srcShort, color: srcColor, label: msg.isForwarded ? 'FWD' : 'SRC'),
      const Padding(padding: EdgeInsets.symmetric(horizontal: 4),
        child: Icon(Icons.arrow_right_alt_rounded, size: 14, color: AppTheme.textSec)),
      _MacChip(mac: msg.destShort, color: AppTheme.textSec, label: 'DST'),
    ]);
  }
}

class _MacChip extends StatelessWidget {
  final String mac;
  final Color color;
  final String label;

  const _MacChip({required this.mac, required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: TextStyle(fontSize: 7, color: color.withOpacity(0.6), letterSpacing: 0.8, fontWeight: FontWeight.w600)),
        Text(mac, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
      ]),
    );
  }
}

class _RssiBar extends StatelessWidget {
  final int rssi;
  final bool compact;

  const _RssiBar({required this.rssi, this.compact = false});

  Color get color {
    if (rssi >= -60) return AppTheme.green;
    if (rssi >= -75) return AppTheme.yellow;
    return AppTheme.fire;
  }

  @override
  Widget build(BuildContext context) {
    final pct   = ((rssi + 100) / 70).clamp(0.0, 1.0);
    final bars  = 4;
    final filled = (pct * bars).round();

    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
      ...List.generate(bars, (i) {
        final h = compact ? 4.0 + i * 2.5 : 5.0 + i * 3.0;
        return Container(
          width: compact ? 3 : 4,
          height: h,
          margin: const EdgeInsets.only(right: 2),
          decoration: BoxDecoration(
            color: i < filled ? color : AppTheme.border,
            borderRadius: BorderRadius.circular(1),
          ),
        );
      }),
      if (!compact) ...[
        const SizedBox(width: 5),
        Text('$rssi', style: TextStyle(fontSize: 10, color: color)),
      ],
    ]);
  }
}

class _StatChip extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _StatChip({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: TextStyle(fontSize: 8, color: color.withOpacity(0.8), letterSpacing: 1.5, fontWeight: FontWeight.w600)),
        const SizedBox(width: 7),
        Text(value, style: TextStyle(fontSize: 14, color: color, fontWeight: FontWeight.w800)),
      ]),
    );
  }
}

class _Badge extends StatelessWidget {
  final String label;
  final Color color;

  const _Badge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Text(label, style: TextStyle(fontSize: 8, color: color, fontWeight: FontWeight.w800, letterSpacing: 1)),
    );
  }
}

class _InfoCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;

  const _InfoCard({required this.label, required this.value, required this.icon, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 9, color: AppTheme.textSec, letterSpacing: 1)),
        ]),
        const SizedBox(height: 8),
        Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: color)),
      ]),
    );
  }
}

class _SidebarHeader extends StatelessWidget {
  final String label;
  final String? trailing;

  const _SidebarHeader({required this.label, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFF1E2435)))),
      child: Row(children: [
        Text(label, style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700, letterSpacing: 2, color: AppTheme.textSec)),
        const Spacer(),
        if (trailing != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(10)),
            child: Text(trailing!, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: AppTheme.textSec)),
          ),
      ]),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(text,
      style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700, letterSpacing: 2, color: AppTheme.textSec));
  }
}

class _IconBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _IconBtn({required this.icon, required this.tooltip, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 36, height: 36,
          decoration: BoxDecoration(color: AppTheme.card, borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppTheme.border)),
          child: Icon(icon, size: 18, color: AppTheme.textSec),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String label;

  const _EmptyState({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 48, color: AppTheme.textMuted),
        const SizedBox(height: 14),
        Text(label, style: const TextStyle(fontSize: 11, letterSpacing: 2.5, color: AppTheme.textSec, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

class _StatusDot extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _StatusDot({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 5, height: 5, decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
      const SizedBox(width: 5),
      Text('$label: ', style: const TextStyle(fontSize: 9, color: AppTheme.textSec, letterSpacing: 1)),
      Text(value, style: TextStyle(fontSize: 9, color: color, fontWeight: FontWeight.w800)),
    ]);
  }
}