// import 'package:flutter/material.dart';
// import 'package:usb_serial/usb_serial.dart';
// import 'dart:typed_data';
// import 'dart:async';
// import 'dart:math';

// // ─────────────────────────────────────────────
// //  DATA MODEL
// // ─────────────────────────────────────────────

// enum MessageType {
//   alarm,   // type == 1
//   // ping,    // type == 2
//   ack,     // type == 3
//   status,  // type == 4
//   unknown,
// }

// extension MessageTypeExt on MessageType {
//   String get label {
//     switch (this) {
//       case MessageType.alarm:  return 'ALARM';
//       // case MessageType.ping:   return 'PING';
//       case MessageType.ack:    return 'ACK';
//       case MessageType.status: return 'STATUS';
//       case MessageType.unknown: return 'DATA';
//     }
//   }

//   Color get color {
//     switch (this) {
//       case MessageType.alarm:  return const Color(0xFFFF3B30);
//       // case MessageType.ping:   return const Color(0xFF00C7BE);
//       case MessageType.ack:    return const Color(0xFF30D158);
//       case MessageType.status: return const Color(0xFFFFD60A);
//       case MessageType.unknown: return const Color(0xFF8E8E93);
//     }
//   }

//   IconData get icon {
//     switch (this) {
//       case MessageType.alarm:  return Icons.local_fire_department_rounded;
//       // case MessageType.ping:   return Icons.wifi_tethering_rounded;
//       case MessageType.ack:    return Icons.check_circle_outline_rounded;
//       case MessageType.status: return Icons.monitor_heart_rounded;
//       case MessageType.unknown: return Icons.data_object_rounded;
//     }
//   }
// }

// MessageType _resolveType(String typeStr) {
//   switch (typeStr.trim()) {
//     case '1': return MessageType.alarm;
//     // case '2': return MessageType.ping;
//     case '3': return MessageType.ack;
//     case '4': return MessageType.status;
//     default:  return MessageType.unknown;
//   }
// }

// class ParsedMessage {
//   final DateTime receivedAt;
//   final String src;
//   final String dest;
//   final String origin;
//   final int rssi;
//   final int msgId;
//   final int ttl;
//   final MessageType type;
//   final String data;
//   final bool isForwarded;

//   ParsedMessage({
//     required this.receivedAt,
//     required this.src,
//     required this.dest,
//     required this.origin,
//     required this.rssi,
//     required this.msgId,
//     required this.ttl,
//     required this.type,
//     required this.data,
//     required this.isForwarded,
//   });

//   /// Shortens a MAC to last 4 chars for display
//   static String shortMac(String mac) =>
//       mac.length >= 4 ? mac.substring(mac.length - 4).toUpperCase() : mac.toUpperCase();

//   String get srcShort  => shortMac(src);
//   String get destShort => shortMac(dest);

//   String get timeLabel {
//     final h = receivedAt.hour.toString().padLeft(2, '0');
//     final m = receivedAt.minute.toString().padLeft(2, '0');
//     final s = receivedAt.second.toString().padLeft(2, '0');
//     final ms = receivedAt.millisecond.toString().padLeft(3, '0');
//     return '$h:$m:$s.$ms';
//   }

//   String get rssiLabel => '$rssi dBm';

//   Color get rssiColor {
//     if (rssi >= -60) return const Color(0xFF30D158);
//     if (rssi >= -75) return const Color(0xFFFFD60A);
//     return const Color(0xFFFF3B30);
//   }
// }

// // ─────────────────────────────────────────────
// //  THEME CONSTANTS
// // ─────────────────────────────────────────────

// const _bg        = Color(0xFF0A0C10);
// const _surface   = Color(0xFF12151C);
// const _card      = Color(0xFF181C26);
// const _border    = Color(0xFF252A38);
// const _textPri   = Color(0xFFE8EAF0);
// const _textSec   = Color(0xFF6B7280);
// const _accent    = Color(0xFFFF3B30);   // fire red
// const _accentBlue = Color(0xFF0A84FF);

// // ─────────────────────────────────────────────
// //  MAIN PAGE
// // ─────────────────────────────────────────────

// class UsbPage extends StatefulWidget {
//   const UsbPage({super.key});

//   @override
//   State<UsbPage> createState() => _UsbPageState();
// }

// class _UsbPageState extends State<UsbPage> with TickerProviderStateMixin {
//   UsbPort? _port;
//   StreamSubscription<UsbEvent>? _usbEventSubscription;

//   final List<ParsedMessage> _logs = [];
//   final ScrollController _scrollController = ScrollController();
//   final Map<String, Color> _deviceColors = {};

//   final List<Color> _palette = const [
//     Color(0xFF0A84FF),
//     Color(0xFF30D158),
//     Color(0xFFFFD60A),
//     Color(0xFFBF5AF2),
//     Color(0xFF00C7BE),
//     Color(0xFFFF9F0A),
//   ];

//   String _buffer = '';
//   bool _isConnected = false;
//   bool _alarmActive = false;
//   int _alarmCount = 0;
//   int _totalMessages = 0;
//   MessageType? _filterType;

//   late AnimationController _pulseController;
//   late AnimationController _alarmController;
//   late Animation<double> _alarmAnim;

//   final Map<String, int> _deviceMessageCount = {};
//   String? _selectedDevice;

//   @override
//   void initState() {
//     super.initState();
//     _pulseController = AnimationController(
//       vsync: this,
//       duration: const Duration(seconds: 2),
//     )..repeat();

//     _alarmController = AnimationController(
//       vsync: this,
//       duration: const Duration(milliseconds: 600),
//     );
//     _alarmAnim = Tween<double>(begin: 0, end: 1).animate(
//       CurvedAnimation(parent: _alarmController, curve: Curves.easeInOut),
//     );

//     _initUsb();
//     _listenUsbEvents();
//   }

//   Future<void> _initUsb() async {
//     List<UsbDevice> devices = await UsbSerial.listDevices();
//     if (devices.isNotEmpty) await _connect(devices.first);
//   }

//   void _listenUsbEvents() {
//     final stream = UsbSerial.usbEventStream;
//     if (stream == null) return;
//     _usbEventSubscription = stream.listen((UsbEvent event) async {
//       if (event.event == UsbEvent.ACTION_USB_ATTACHED && event.device != null) {
//         await _connect(event.device!);
//       } else if (event.event == UsbEvent.ACTION_USB_DETACHED) {
//         _disconnect();
//       }
//     });
//   }

//   Future<void> _connect(UsbDevice device) async {
//     _disconnect();
//     _port = await device.create();
//     if (!await _port!.open()) return;

//     await _port!.setDTR(true);
//     await _port!.setRTS(true);
//     await _port!.setPortParameters(
//       115200, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE,
//     );

//     _port!.inputStream!.listen(
//       (Uint8List data) {
//         _buffer += String.fromCharCodes(data);
//         while (_buffer.contains('\n')) {
//           int idx = _buffer.indexOf('\n');
//           String line = _buffer.substring(0, idx).trim();
//           _buffer = _buffer.substring(idx + 1);
//           if (line.isNotEmpty) _parseMessage(line);
//         }
//       },
//       onDone: _disconnect,
//       onError: (_) => _disconnect(),
//     );

//     setState(() => _isConnected = true);
//   }

//   void _disconnect() {
//     _port?.close();
//     _port = null;
//     if (mounted) setState(() => _isConnected = false);
//   }

//   void _parseMessage(String line) {
//     final parts = line.split(';');
//     if (parts.length < 7) return;

//     final msgType = _resolveType(parts[6]);
//     final src = parts[0].trim().toUpperCase();

//     if (!_deviceColors.containsKey(src)) {
//       _deviceColors[src] = _palette[_deviceColors.length % _palette.length];
//     }
//     _deviceMessageCount[src] = (_deviceMessageCount[src] ?? 0) + 1;

//     final msg = ParsedMessage(
//       receivedAt: DateTime.now(),
//       src: src,
//       dest: parts[1].trim().toUpperCase(),
//       origin: parts[2].trim().toUpperCase(),
//       rssi: int.tryParse(parts[3].trim()) ?? 0,
//       msgId: int.tryParse(parts[4].trim()) ?? 0,
//       ttl: int.tryParse(parts[5].trim()) ?? 0,
//       type: msgType,
//       data: parts.length > 7 ? parts[7].trim() : '',
//       isForwarded: parts[0].trim().toUpperCase() != parts[2].trim().toUpperCase(),
//     );

//     setState(() {
//       _logs.add(msg);
//       _totalMessages++;
//       if (msgType == MessageType.alarm) {
//         _alarmCount++;
//         _alarmActive = true;
//         _alarmController.repeat(reverse: true);
//       }
//     });

//     _scrollToBottom();
//   }

//   void _clearLogs() => setState(() {
//     _logs.clear();
//     _alarmCount = 0;
//     _alarmActive = false;
//     _totalMessages = 0;
//     _deviceMessageCount.clear();
//     _alarmController.stop();
//     _alarmController.reset();
//   });

//   void _dismissAlarm() => setState(() {
//     _alarmActive = false;
//     _alarmController.stop();
//     _alarmController.reset();
//   });

//   void _scrollToBottom() {
//     WidgetsBinding.instance.addPostFrameCallback((_) {
//       if (_scrollController.hasClients) {
//         _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
//       }
//     });
//   }

//   @override
//   void dispose() {
//     _usbEventSubscription?.cancel();
//     _port?.close();
//     _pulseController.dispose();
//     _alarmController.dispose();
//     super.dispose();
//   }

//   List<ParsedMessage> get _filteredLogs {
//     var list = _selectedDevice != null
//         ? _logs.where((l) => l.src == _selectedDevice).toList()
//         : List<ParsedMessage>.from(_logs);
//     if (_filterType != null) {
//       list = list.where((l) => l.type == _filterType).toList();
//     }
//     return list;
//   }

//   @override
//   Widget build(BuildContext context) {
//     return Theme(
//       data: ThemeData.dark(),
//       child: Scaffold(
//         backgroundColor: _bg,
//         body: Column(
//           children: [
//             _TopBar(
//               isConnected: _isConnected,
//               alarmActive: _alarmActive,
//               alarmCount: _alarmCount,
//               totalMessages: _totalMessages,
//               alarmAnim: _alarmAnim,
//               onClear: _clearLogs,
//               onDismissAlarm: _dismissAlarm,
//             ),
//             Expanded(
//               child: Row(
//                 crossAxisAlignment: CrossAxisAlignment.start,
//                 children: [
//                   // ── Left sidebar: device list ──
//                   _DeviceSidebar(
//                     deviceColors: _deviceColors,
//                     deviceMessageCount: _deviceMessageCount,
//                     selectedDevice: _selectedDevice,
//                     pulseController: _pulseController,
//                     onSelect: (mac) => setState(() {
//                       _selectedDevice = _selectedDevice == mac ? null : mac;
//                     }),
//                   ),
//                   // ── Main content ──
//                   Expanded(
//                     child: Column(
//                       children: [
//                         _FilterBar(
//                           selected: _filterType,
//                           logs: _logs,
//                           onSelect: (t) => setState(() {
//                             _filterType = _filterType == t ? null : t;
//                           }),
//                         ),
//                         Expanded(child: _MessageFeed(
//                           logs: _filteredLogs,
//                           deviceColors: _deviceColors,
//                           scrollController: _scrollController,
//                         )),
//                       ],
//                     ),
//                   ),
//                 ],
//               ),
//             ),
//             _StatusBar(logs: _logs, isConnected: _isConnected),
//           ],
//         ),
//       ),
//     );
//   }
// }

// // ─────────────────────────────────────────────
// //  TOP BAR
// // ─────────────────────────────────────────────

// class _TopBar extends StatelessWidget {
//   final bool isConnected;
//   final bool alarmActive;
//   final int alarmCount;
//   final int totalMessages;
//   final Animation<double> alarmAnim;
//   final VoidCallback onClear;
//   final VoidCallback onDismissAlarm;

//   const _TopBar({
//     required this.isConnected,
//     required this.alarmActive,
//     required this.alarmCount,
//     required this.totalMessages,
//     required this.alarmAnim,
//     required this.onClear,
//     required this.onDismissAlarm,
//   });

//   @override
//   Widget build(BuildContext context) {
//     return AnimatedBuilder(
//       animation: alarmAnim,
//       builder: (context, child) {
//         final alarmBg = alarmActive
//             ? Color.lerp(const Color(0xFF1A0A0A), const Color(0xFF3A0808), alarmAnim.value)!
//             : _surface;

//         return Container(
//           decoration: BoxDecoration(
//             color: alarmBg,
//             border: Border(bottom: BorderSide(color: _border, width: 1)),
//           ),
//           padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
//           child: Row(
//             children: [
//               // Logo + title
//               Container(
//                 width: 36, height: 36,
//                 decoration: BoxDecoration(
//                   color: _accent.withOpacity(0.15),
//                   borderRadius: BorderRadius.circular(8),
//                   border: Border.all(color: _accent.withOpacity(0.4), width: 1),
//                 ),
//                 child: const Icon(Icons.local_fire_department_rounded, color: _accent, size: 20),
//               ),
//               const SizedBox(width: 12),
//               Column(
//                 crossAxisAlignment: CrossAxisAlignment.start,
//                 mainAxisSize: MainAxisSize.min,
//                 children: [
//                   Text('FIREMESH CENTRAL',
//                     style: TextStyle(
//                       fontFamily: 'monospace',
//                       fontSize: 14,
//                       fontWeight: FontWeight.w700,
//                       color: _textPri,
//                       letterSpacing: 2,
//                     )),
//                   Text('ESP-NOW IoT Monitor',
//                     style: TextStyle(fontSize: 11, color: _textSec, letterSpacing: 0.5)),
//                 ],
//               ),

//               const Spacer(),

//               // Alarm banner
//               if (alarmActive) ...[
//                 AnimatedBuilder(
//                   animation: alarmAnim,
//                   builder: (_, __) => Container(
//                     padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
//                     decoration: BoxDecoration(
//                       color: Color.lerp(
//                         const Color(0xFFFF3B30).withOpacity(0.2),
//                         const Color(0xFFFF3B30).withOpacity(0.5),
//                         alarmAnim.value,
//                       ),
//                       borderRadius: BorderRadius.circular(6),
//                       border: Border.all(color: _accent, width: 1),
//                     ),
//                     child: Row(
//                       mainAxisSize: MainAxisSize.min,
//                       children: [
//                         const Icon(Icons.warning_amber_rounded, color: _accent, size: 16),
//                         const SizedBox(width: 8),
//                         Text('$alarmCount ALARM${alarmCount != 1 ? 'S' : ''} ACTIVE',
//                           style: const TextStyle(
//                             color: _accent, fontSize: 12,
//                             fontWeight: FontWeight.w700,
//                             letterSpacing: 1.5,
//                           )),
//                         const SizedBox(width: 12),
//                         GestureDetector(
//                           onTap: onDismissAlarm,
//                           child: const Icon(Icons.close_rounded, color: _accent, size: 16),
//                         ),
//                       ],
//                     ),
//                   ),
//                 ),
//                 const SizedBox(width: 12),
//               ],

//               // Stats chips
//               _StatChip(label: 'PACKETS', value: totalMessages.toString(), color: _accentBlue),
//               const SizedBox(width: 8),

//               // Connection status
//               Container(
//                 padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
//                 decoration: BoxDecoration(
//                   color: (isConnected ? const Color(0xFF30D158) : _accent).withOpacity(0.12),
//                   borderRadius: BorderRadius.circular(6),
//                   border: Border.all(
//                     color: isConnected ? const Color(0xFF30D158) : _accent,
//                     width: 1,
//                   ),
//                 ),
//                 child: Row(
//                   mainAxisSize: MainAxisSize.min,
//                   children: [
//                     Container(
//                       width: 6, height: 6,
//                       decoration: BoxDecoration(
//                         shape: BoxShape.circle,
//                         color: isConnected ? const Color(0xFF30D158) : _accent,
//                       ),
//                     ),
//                     const SizedBox(width: 6),
//                     Text(
//                       isConnected ? 'USB LIVE' : 'OFFLINE',
//                       style: TextStyle(
//                         fontSize: 11,
//                         fontWeight: FontWeight.w700,
//                         letterSpacing: 1.5,
//                         color: isConnected ? const Color(0xFF30D158) : _accent,
//                       ),
//                     ),
//                   ],
//                 ),
//               ),
//               const SizedBox(width: 12),

//               // Clear button
//               IconButton(
//                 icon: const Icon(Icons.delete_sweep_rounded, size: 20),
//                 color: _textSec,
//                 onPressed: onClear,
//                 tooltip: 'Clear logs',
//                 style: IconButton.styleFrom(
//                   backgroundColor: _card,
//                   shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
//                 ),
//               ),
//             ],
//           ),
//         );
//       },
//     );
//   }
// }

// class _StatChip extends StatelessWidget {
//   final String label;
//   final String value;
//   final Color color;

//   const _StatChip({required this.label, required this.value, required this.color});

//   @override
//   Widget build(BuildContext context) {
//     return Container(
//       padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
//       decoration: BoxDecoration(
//         color: color.withOpacity(0.1),
//         borderRadius: BorderRadius.circular(6),
//         border: Border.all(color: color.withOpacity(0.3), width: 1),
//       ),
//       child: Row(
//         mainAxisSize: MainAxisSize.min,
//         children: [
//           Text(label, style: TextStyle(fontSize: 9, color: color.withOpacity(0.8), letterSpacing: 1.5, fontWeight: FontWeight.w600)),
//           const SizedBox(width: 6),
//           Text(value, style: TextStyle(fontSize: 13, color: color, fontFamily: 'monospace', fontWeight: FontWeight.w700)),
//         ],
//       ),
//     );
//   }
// }

// // ─────────────────────────────────────────────
// //  DEVICE SIDEBAR
// // ─────────────────────────────────────────────

// class _DeviceSidebar extends StatelessWidget {
//   final Map<String, Color> deviceColors;
//   final Map<String, int> deviceMessageCount;
//   final String? selectedDevice;
//   final AnimationController pulseController;
//   final ValueChanged<String> onSelect;

//   const _DeviceSidebar({
//     required this.deviceColors,
//     required this.deviceMessageCount,
//     required this.selectedDevice,
//     required this.pulseController,
//     required this.onSelect,
//   });

//   @override
//   Widget build(BuildContext context) {
//     final entries = deviceColors.entries.toList();

//     return Container(
//       width: 180,
//       decoration: BoxDecoration(
//         color: _surface,
//         border: Border(right: BorderSide(color: _border, width: 1)),
//       ),
//       child: Column(
//         crossAxisAlignment: CrossAxisAlignment.start,
//         children: [
//           // ── Header ──
//           Padding(
//             padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
//             child: Text('NODES',
//               style: TextStyle(
//                 fontSize: 10,
//                 fontWeight: FontWeight.w700,
//                 letterSpacing: 2,
//                 color: _textSec,
//               )),
//           ),

//           // ── Scrollable node list ──
//           Expanded(
//             child: entries.isEmpty
//                 ? Padding(
//                     padding: const EdgeInsets.all(16),
//                     child: Text('No devices yet',
//                       style: TextStyle(fontSize: 11, color: _textSec)),
//                   )
//                 : ListView.builder(
//                     padding: const EdgeInsets.only(bottom: 8),
//                     itemCount: entries.length,
//                     itemBuilder: (context, i) {
//                       final mac = entries[i].key;
//                       final color = entries[i].value;
//                       final count = deviceMessageCount[mac] ?? 0;
//                       final isSelected = selectedDevice == mac;

//                       return GestureDetector(
//                         onTap: () => onSelect(mac),
//                         child: AnimatedContainer(
//                           duration: const Duration(milliseconds: 200),
//                           margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
//                           padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
//                           decoration: BoxDecoration(
//                             color: isSelected ? color.withOpacity(0.15) : Colors.transparent,
//                             borderRadius: BorderRadius.circular(8),
//                             border: Border.all(
//                               color: isSelected ? color.withOpacity(0.5) : Colors.transparent,
//                               width: 1,
//                             ),
//                           ),
//                           child: Row(
//                             children: [
//                               AnimatedBuilder(
//                                 animation: pulseController,
//                                 builder: (_, __) {
//                                   return Stack(
//                                     alignment: Alignment.center,
//                                     children: [
//                                       Container(
//                                         width: 18, height: 18,
//                                         decoration: BoxDecoration(
//                                           shape: BoxShape.circle,
//                                           color: color.withOpacity(
//                                             0.15 * (1 - pulseController.value),
//                                           ),
//                                         ),
//                                       ),
//                                       Container(
//                                         width: 8, height: 8,
//                                         decoration: BoxDecoration(
//                                           shape: BoxShape.circle,
//                                           color: color,
//                                           boxShadow: [BoxShadow(color: color.withOpacity(0.5), blurRadius: 6)],
//                                         ),
//                                       ),
//                                     ],
//                                   );
//                                 },
//                               ),
//                               const SizedBox(width: 10),
//                               Expanded(
//                                 child: Column(
//                                   crossAxisAlignment: CrossAxisAlignment.start,
//                                   children: [
//                                     Text(
//                                       ParsedMessage.shortMac(mac),
//                                       style: TextStyle(
//                                         fontSize: 12,
//                                         fontFamily: 'monospace',
//                                         fontWeight: FontWeight.w700,
//                                         color: isSelected ? color : _textPri,
//                                       ),
//                                     ),
//                                     Text(
//                                       '$count pkts',
//                                       style: TextStyle(fontSize: 10, color: _textSec),
//                                     ),
//                                   ],
//                                 ),
//                               ),
//                             ],
//                           ),
//                         ),
//                       );
//                     },
//                   ),
//           ),

//           // ── Mesh topology (fixed at bottom) ──
//           Container(
//             decoration: BoxDecoration(
//               border: Border(top: BorderSide(color: _border, width: 1)),
//             ),
//             padding: const EdgeInsets.all(12),
//             child: Column(
//               crossAxisAlignment: CrossAxisAlignment.start,
//               mainAxisSize: MainAxisSize.min,
//               children: [
//                 Text('MESH TOPOLOGY',
//                   style: TextStyle(fontSize: 9, letterSpacing: 2, color: _textSec, fontWeight: FontWeight.w700)),
//                 const SizedBox(height: 8),
//                 _MiniMeshVisual(deviceColors: deviceColors),
//               ],
//             ),
//           ),
//         ],
//       ),
//     );
//   }
// }

// class _MiniMeshVisual extends StatelessWidget {
//   final Map<String, Color> deviceColors;

//   const _MiniMeshVisual({required this.deviceColors});

//   @override
//   Widget build(BuildContext context) {
//     final entries = deviceColors.entries.toList();
//     if (entries.isEmpty) {
//       return Container(
//         height: 80,
//         decoration: BoxDecoration(
//           color: _card,
//           borderRadius: BorderRadius.circular(8),
//           border: Border.all(color: _border),
//         ),
//         child: Center(
//           child: Text('No nodes', style: TextStyle(fontSize: 10, color: _textSec)),
//         ),
//       );
//     }

//     return Container(
//       height: 90,
//       decoration: BoxDecoration(
//         color: _card,
//         borderRadius: BorderRadius.circular(8),
//         border: Border.all(color: _border),
//       ),
//       child: CustomPaint(
//         painter: _MeshPainter(entries),
//         child: const SizedBox.expand(),
//       ),
//     );
//   }
// }

// class _MeshPainter extends CustomPainter {
//   final List<MapEntry<String, Color>> nodes;

//   _MeshPainter(this.nodes);

//   @override
//   void paint(Canvas canvas, Size size) {
//     final rng = Random(42);
//     final positions = <Offset>[];

//     for (int i = 0; i < nodes.length; i++) {
//       final x = 16.0 + rng.nextDouble() * (size.width - 32);
//       final y = 12.0 + rng.nextDouble() * (size.height - 24);
//       positions.add(Offset(x, y));
//     }

//     // Draw connections
//     final linePaint = Paint()
//       ..strokeWidth = 1
//       ..style = PaintingStyle.stroke;

//     for (int i = 0; i < positions.length; i++) {
//       for (int j = i + 1; j < positions.length; j++) {
//         final dist = (positions[i] - positions[j]).distance;
//         if (dist < 80) {
//           linePaint.color = const Color(0xFF252A38);
//           canvas.drawLine(positions[i], positions[j], linePaint);
//         }
//       }
//     }

//     // Draw nodes
//     for (int i = 0; i < nodes.length; i++) {
//       final color = nodes[i].value;
//       final pos = positions[i];

//       canvas.drawCircle(pos, 5,
//         Paint()..color = color.withOpacity(0.25));
//       canvas.drawCircle(pos, 3,
//         Paint()..color = color);
//     }
//   }

//   @override
//   bool shouldRepaint(_MeshPainter old) => old.nodes != nodes;
// }

// // ─────────────────────────────────────────────
// //  FILTER BAR
// // ─────────────────────────────────────────────

// class _FilterBar extends StatelessWidget {
//   final MessageType? selected;
//   final List<ParsedMessage> logs;
//   final ValueChanged<MessageType> onSelect;

//   const _FilterBar({required this.selected, required this.logs, required this.onSelect});

//   @override
//   Widget build(BuildContext context) {
//     final types = MessageType.values;

//     return Container(
//       padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
//       decoration: BoxDecoration(
//         color: _surface,
//         border: Border(bottom: BorderSide(color: _border, width: 1)),
//       ),
//       child: Row(
//         children: [
//           Text('FILTER', style: TextStyle(fontSize: 9, letterSpacing: 2, color: _textSec, fontWeight: FontWeight.w700)),
//           const SizedBox(width: 12),
//           ...types.map((t) {
//             final count = logs.where((l) => l.type == t).length;
//             final isSelected = selected == t;
//             return Padding(
//               padding: const EdgeInsets.only(right: 6),
//               child: GestureDetector(
//                 onTap: () => onSelect(t),
//                 child: AnimatedContainer(
//                   duration: const Duration(milliseconds: 150),
//                   padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
//                   decoration: BoxDecoration(
//                     color: isSelected ? t.color.withOpacity(0.2) : _card,
//                     borderRadius: BorderRadius.circular(5),
//                     border: Border.all(
//                       color: isSelected ? t.color : _border,
//                       width: 1,
//                     ),
//                   ),
//                   child: Row(
//                     mainAxisSize: MainAxisSize.min,
//                     children: [
//                       Icon(t.icon, size: 12, color: isSelected ? t.color : _textSec),
//                       const SizedBox(width: 5),
//                       Text(t.label,
//                         style: TextStyle(
//                           fontSize: 10,
//                           fontWeight: FontWeight.w700,
//                           letterSpacing: 0.8,
//                           color: isSelected ? t.color : _textSec,
//                         )),
//                       if (count > 0) ...[
//                         const SizedBox(width: 5),
//                         Container(
//                           padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
//                           decoration: BoxDecoration(
//                             color: isSelected ? t.color.withOpacity(0.3) : _border,
//                             borderRadius: BorderRadius.circular(10),
//                           ),
//                           child: Text('$count',
//                             style: TextStyle(
//                               fontSize: 9,
//                               fontWeight: FontWeight.w700,
//                               color: isSelected ? t.color : _textSec,
//                             )),
//                         ),
//                       ],
//                     ],
//                   ),
//                 ),
//               ),
//             );
//           }),
//         ],
//       ),
//     );
//   }
// }

// // ─────────────────────────────────────────────
// //  MESSAGE FEED
// // ─────────────────────────────────────────────

// class _MessageFeed extends StatelessWidget {
//   final List<ParsedMessage> logs;
//   final Map<String, Color> deviceColors;
//   final ScrollController scrollController;

//   const _MessageFeed({
//     required this.logs,
//     required this.deviceColors,
//     required this.scrollController,
//   });

//   @override
//   Widget build(BuildContext context) {
//     if (logs.isEmpty) {
//       return Center(
//         child: Column(
//           mainAxisSize: MainAxisSize.min,
//           children: [
//             Icon(Icons.sensors_rounded, size: 48, color: _textSec.withOpacity(0.4)),
//             const SizedBox(height: 12),
//             Text('AWAITING MESH PACKETS',
//               style: TextStyle(
//                 fontSize: 12,
//                 letterSpacing: 2,
//                 color: _textSec.withOpacity(0.5),
//                 fontWeight: FontWeight.w600,
//               )),
//           ],
//         ),
//       );
//     }

//     return ListView.builder(
//       controller: scrollController,
//       itemCount: logs.length,
//       padding: const EdgeInsets.all(12),
//       itemBuilder: (context, index) {
//         final msg = logs[index];
//         final isLatest = index == logs.length - 1;
//         return _MessageRow(
//           message: msg,
//           deviceColor: deviceColors[msg.src] ?? Colors.grey,
//           isLatest: isLatest,
//         );
//       },
//     );
//   }
// }

// class _MessageRow extends StatelessWidget {
//   final ParsedMessage message;
//   final Color deviceColor;
//   final bool isLatest;

//   const _MessageRow({
//     required this.message,
//     required this.deviceColor,
//     required this.isLatest,
//   });

//   @override
//   Widget build(BuildContext context) {
//     final isAlarm = message.type == MessageType.alarm;

//     return Container(
//       margin: const EdgeInsets.only(bottom: 4),
//       decoration: BoxDecoration(
//         color: isAlarm
//             ? const Color(0xFFFF3B30).withOpacity(0.08)
//             : _card,
//         borderRadius: BorderRadius.circular(8),
//         border: Border.all(
//           color: isAlarm
//               ? const Color(0xFFFF3B30).withOpacity(0.4)
//               : (isLatest ? deviceColor.withOpacity(0.3) : _border),
//           width: isAlarm ? 1 : 1,
//         ),
//       ),
//       child: ClipRRect(
//         borderRadius: BorderRadius.circular(8),
//         child: IntrinsicHeight(
//           child: Row(
//             children: [
//               // Left color accent bar (device color)
//               Container(width: 3, color: deviceColor),

//               // Content
//               Expanded(
//                 child: Padding(
//                   padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
//                   child: Row(
//                     crossAxisAlignment: CrossAxisAlignment.center,
//                     children: [
//                       // Timestamp
//                       SizedBox(
//                         width: 95,
//                         child: Text(message.timeLabel,
//                           style: TextStyle(
//                             fontSize: 10,
//                             fontFamily: 'monospace',
//                             color: _textSec,
//                           )),
//                       ),

//                       // Type badge
//                       _TypeBadge(type: message.type),

//                       const SizedBox(width: 12),

//                       // SRC → DEST
//                       _MacFlow(
//                         src: message.srcShort,
//                         dest: message.destShort,
//                         srcColor: deviceColor,
//                         forwarded: message.isForwarded,
//                       ),

//                       const SizedBox(width: 12),

//                       // RSSI bar
//                       _RssiWidget(rssi: message.rssi, color: message.rssiColor),

//                       const SizedBox(width: 12),

//                       // Message ID + TTL
//                       Column(
//                         crossAxisAlignment: CrossAxisAlignment.start,
//                         mainAxisSize: MainAxisSize.min,
//                         children: [
//                           Text('ID ${message.msgId}',
//                             style: TextStyle(
//                               fontSize: 10,
//                               fontFamily: 'monospace',
//                               color: _textSec,
//                             )),
//                           Text('TTL ${message.ttl}',
//                             style: TextStyle(
//                               fontSize: 10,
//                               color: _textSec.withOpacity(0.6),
//                             )),
//                         ],
//                       ),

//                       const SizedBox(width: 12),

//                       // Data payload
//                       if (message.data.isNotEmpty)
//                         Container(
//                           padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
//                           decoration: BoxDecoration(
//                             color: const Color(0xFF252A38),
//                             borderRadius: BorderRadius.circular(4),
//                           ),
//                           child: Text('"${message.data}"',
//                             style: TextStyle(
//                               fontSize: 11,
//                               fontFamily: 'monospace',
//                               color: _textPri.withOpacity(0.7),
//                             )),
//                         ),

//                       const Spacer(),

//                       // Forwarded badge
//                       if (message.isForwarded)
//                         Container(
//                           padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
//                           decoration: BoxDecoration(
//                             color: const Color(0xFFBF5AF2).withOpacity(0.1),
//                             borderRadius: BorderRadius.circular(4),
//                             border: Border.all(color: const Color(0xFFBF5AF2).withOpacity(0.3)),
//                           ),
//                           child: const Text('FWD',
//                             style: TextStyle(
//                               fontSize: 9,
//                               color: Color(0xFFBF5AF2),
//                               fontWeight: FontWeight.w700,
//                               letterSpacing: 1,
//                             )),
//                         ),
//                     ],
//                   ),
//                 ),
//               ),
//             ],
//           ),
//         ),
//       ),
//     );
//   }
// }

// class _TypeBadge extends StatelessWidget {
//   final MessageType type;
//   const _TypeBadge({required this.type});

//   @override
//   Widget build(BuildContext context) {
//     return Container(
//       padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
//       decoration: BoxDecoration(
//         color: type.color.withOpacity(0.15),
//         borderRadius: BorderRadius.circular(4),
//         border: Border.all(color: type.color.withOpacity(0.4)),
//       ),
//       child: Row(
//         mainAxisSize: MainAxisSize.min,
//         children: [
//           Icon(type.icon, size: 10, color: type.color),
//           const SizedBox(width: 4),
//           Text(type.label,
//             style: TextStyle(
//               fontSize: 10,
//               fontWeight: FontWeight.w700,
//               color: type.color,
//               letterSpacing: 0.8,
//             )),
//         ],
//       ),
//     );
//   }
// }

// class _MacFlow extends StatelessWidget {
//   final String src;
//   final String dest;
//   final Color srcColor;
//   final bool forwarded;

//   const _MacFlow({
//     required this.src,
//     required this.dest,
//     required this.srcColor,
//     required this.forwarded,
//   });

//   @override
//   Widget build(BuildContext context) {
//     return Row(
//       mainAxisSize: MainAxisSize.min,
//       children: [
//         _MacChip(mac: src, color: srcColor),
//         Padding(
//           padding: const EdgeInsets.symmetric(horizontal: 6),
//           child: Icon(
//             Icons.arrow_forward_rounded,
//             size: 12,
//             color: _textSec.withOpacity(0.5),
//           ),
//         ),
//         _MacChip(mac: dest, color: _textSec.withOpacity(0.7)),
//       ],
//     );
//   }
// }

// class _MacChip extends StatelessWidget {
//   final String mac;
//   final Color color;
//   const _MacChip({required this.mac, required this.color});

//   @override
//   Widget build(BuildContext context) {
//     return Container(
//       padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
//       decoration: BoxDecoration(
//         color: color.withOpacity(0.12),
//         borderRadius: BorderRadius.circular(4),
//       ),
//       child: Text(mac,
//         style: TextStyle(
//           fontSize: 11,
//           fontFamily: 'monospace',
//           fontWeight: FontWeight.w600,
//           color: color,
//         )),
//     );
//   }
// }

// class _RssiWidget extends StatelessWidget {
//   final int rssi;
//   final Color color;

//   const _RssiWidget({required this.rssi, required this.color});

//   @override
//   Widget build(BuildContext context) {
//     // Normalize: -100 = 0%, -30 = 100%
//     final pct = ((rssi + 100) / 70).clamp(0.0, 1.0);
//     final bars = 4;
//     final filled = (pct * bars).round();

//     return Row(
//       mainAxisSize: MainAxisSize.min,
//       crossAxisAlignment: CrossAxisAlignment.end,
//       children: [
//         ...List.generate(bars, (i) {
//           final active = i < filled;
//           final barH = 5.0 + i * 3.0;
//           return Container(
//             width: 4,
//             height: barH,
//             margin: const EdgeInsets.only(right: 2),
//             decoration: BoxDecoration(
//               color: active ? color : _border,
//               borderRadius: BorderRadius.circular(1),
//             ),
//           );
//         }),
//         const SizedBox(width: 5),
//         Text('$rssi',
//           style: TextStyle(
//             fontSize: 10,
//             fontFamily: 'monospace',
//             color: color,
//           )),
//       ],
//     );
//   }
// }

// // ─────────────────────────────────────────────
// //  STATUS BAR
// // ─────────────────────────────────────────────

// class _StatusBar extends StatelessWidget {
//   final List<ParsedMessage> logs;
//   final bool isConnected;

//   const _StatusBar({required this.logs, required this.isConnected});

//   @override
//   Widget build(BuildContext context) {
//     final alarms = logs.where((l) => l.type == MessageType.alarm).length;
//     // final pings = logs.where((l) => l.type == MessageType.ping).length;
//     final acks = logs.where((l) => l.type == MessageType.ack).length;

//     return Container(
//       padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
//       decoration: BoxDecoration(
//         color: _surface,
//         border: Border(top: BorderSide(color: _border, width: 1)),
//       ),
//       child: Row(
//         children: [
//           _StatusItem(label: 'ALARMS', value: '$alarms', color: const Color(0xFFFF3B30)),
//           const SizedBox(width: 20),
//           // _StatusItem(label: 'PINGS', value: '$pings', color: const Color(0xFF00C7BE)),
//           // const SizedBox(width: 20),
//           _StatusItem(label: 'ACKS', value: '$acks', color: const Color(0xFF30D158)),
//           const Spacer(),
//           Text('ESP-NOW MESH • 115200 BAUD • ${isConnected ? "LIVE" : "IDLE"}',
//             style: TextStyle(
//               fontSize: 9,
//               letterSpacing: 1.5,
//               color: _textSec.withOpacity(0.5),
//               fontFamily: 'monospace',
//             )),
//         ],
//       ),
//     );
//   }
// }

// class _StatusItem extends StatelessWidget {
//   final String label;
//   final String value;
//   final Color color;

//   const _StatusItem({required this.label, required this.value, required this.color});

//   @override
//   Widget build(BuildContext context) {
//     return Row(
//       mainAxisSize: MainAxisSize.min,
//       children: [
//         Container(width: 6, height: 6, decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
//         const SizedBox(width: 5),
//         Text('$label: ',
//           style: TextStyle(fontSize: 10, color: _textSec, letterSpacing: 1)),
//         Text(value,
//           style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w700, fontFamily: 'monospace')),
//       ],
//     );
//   }
// }