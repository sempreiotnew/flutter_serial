import 'package:flutter/material.dart';
import 'usb_page.dart'; // if separated

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return  MaterialApp(
      home: FireMeshPage(),
    );
  }
}