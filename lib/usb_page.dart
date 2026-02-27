
import 'package:flutter/material.dart';
import 'package:usb_serial/usb_serial.dart';
import 'dart:typed_data';

class UsbPage extends StatefulWidget {
  @override
  _UsbPageState createState() => _UsbPageState();
}

class _UsbPageState extends State<UsbPage> {

  UsbPort? _port;
  String _received = "";

  @override
  void initState() {
    super.initState();
    _initUsb();
  }

  Future<void> _initUsb() async {
    List<UsbDevice> devices = await UsbSerial.listDevices();

    if (devices.isEmpty) {
      print("No USB devices found");
      return;
    }

    UsbDevice device = devices.first;

    _port = await device.create();
    bool openResult = await _port!.open();

    if (!openResult) {
      print("Failed to open port");
      return;
    }

    await _port!.setDTR(true);
    await _port!.setRTS(true);

    await _port!.setPortParameters(
      115200,
      UsbPort.DATABITS_8,
      UsbPort.STOPBITS_1,
      UsbPort.PARITY_NONE,
    );

    _port!.inputStream!.listen((Uint8List data) {
      setState(() {
        _received += String.fromCharCodes(data);
      });
    });

    // Send Hello to ESP32
    await _port!.write(Uint8List.fromList("Hello ESP32!\n".codeUnits));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text("USB Serial Example")),
      body: Center(
        child: Text(_received),
      ),
    );
  }
}