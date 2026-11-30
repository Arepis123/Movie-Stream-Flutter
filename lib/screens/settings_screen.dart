import 'package:flutter/material.dart';

import '../services/torrent_service.dart';
import '../services/ui_scale.dart';
import '../services/yts_api.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _url = TextEditingController();
  String? _result;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    YtsApi.baseUrl().then((u) => setState(() => _url.text = u));
  }

  Future<void> _editUrlTv() async {
    final ctrl = TextEditingController(text: _url.text);
    final v = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('YTS API domain'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.url,
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ctrl.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (v != null) setState(() => _url.text = v.trim());
  }

  Future<void> _test() async {
    if (_testing) return;
    setState(() {
      _testing = true;
      _result = null;
    });
    try {
      var u = _url.text.trim();
      if (!u.startsWith('http')) u = 'https://$u';
      final count = await YtsApi.ping(u);
      await YtsApi.setBaseUrl(u);
      _result = 'Connected: $count movies. Saved.';
    } catch (e) {
      _result = 'Failed: $e';
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (TorrentService.isTv) ...[
            Text('Screen size', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text(
              'How big text and posters look on the TV.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            ValueListenableBuilder<double>(
              valueListenable: UiScale.value,
              builder: (_, cur, _) => Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final e in UiScale.options.entries)
                    ChoiceChip(
                      label: Text(e.value),
                      selected: cur == e.key,
                      onSelected: (_) => UiScale.set(e.key),
                    ),
                ],
              ),
            ),
            const Divider(height: 40),
          ],
          Text(
            'YTS API domain',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          const Text(
            'If YTS is blocked on your network, connect your VPN first. '
            'If the domain changes, enter the new mirror here.',
            style: TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 12),
          // On TV a TextField can't be activated with the remote's OK button
          // (onTap only fires for touch) and traps the D-pad, so show a
          // button that opens an edit dialog instead.
          if (TorrentService.isTv)
            OutlinedButton.icon(
              onPressed: _editUrlTv,
              icon: const Icon(Icons.edit),
              label: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _url.text.isEmpty ? YtsApi.defaultBaseUrl : _url.text,
                ),
              ),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 18,
                ),
              ),
            )
          else
            TextField(
              controller: _url,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: YtsApi.defaultBaseUrl,
              ),
              keyboardType: TextInputType.url,
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton(
                // Stay enabled while testing: a disabled button loses D-pad focus.
                onPressed: _test,
                child: const Text('Test & save'),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: () =>
                    setState(() => _url.text = YtsApi.defaultBaseUrl),
                child: const Text('Reset'),
              ),
            ],
          ),
          if (_testing)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
          if (_result != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_result!),
            ),
          const Divider(height: 40),
          const Text('Storage', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          const Text(
            'Streams are cached temporarily and deleted when you close the player.\n'
            'Downloads are saved in Android/data/com.personal.movie_stream/files/downloads and remain until you delete them.',
            style: TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 16),
          const Text('Privacy', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          const Text(
            'Torrenting uploads pieces to other peers while you watch or download. '
            'Keep your VPN on for the whole session, not just while browsing.',
            style: TextStyle(fontSize: 12),
          ),
        ],
      ),
    );
  }
}
