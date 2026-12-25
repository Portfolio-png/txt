import 'package:flutter/material.dart';

import '../core/services/bundled_server.dart';

/// Holds the app back until the demo's own server answers (doc 19), so the
/// sign-in never runs against a server that is still starting.
class BundledServerGate extends StatefulWidget {
  const BundledServerGate({
    super.key,
    required this.baseUrl,
    required this.child,
  });

  final String baseUrl;
  final Widget child;

  @override
  State<BundledServerGate> createState() => _BundledServerGateState();
}

class _BundledServerGateState extends State<BundledServerGate> {
  bool _ready = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    setState(() => _problem = null);
    final problem = await BundledServer.ensureRunning(widget.baseUrl);
    if (!mounted) return;
    setState(() {
      _problem = problem;
      _ready = problem == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    final problem = _problem;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Linesight',
      home: Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: problem == null
                  ? const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 24),
                        Text(
                          'Starting Linesight…',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(height: 8),
                        Text(
                          'The first start takes up to a minute.',
                          style: TextStyle(fontSize: 15),
                        ),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Linesight could not start',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Flexible(
                          child: SingleChildScrollView(
                            child: SelectableText(
                              problem,
                              style: const TextStyle(fontSize: 14),
                            ),
                          ),
                        ),
                        const SizedBox(height: 24),
                        FilledButton(
                          onPressed: _start,
                          child: const Text(
                            'Try again',
                            style: TextStyle(fontSize: 15),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
