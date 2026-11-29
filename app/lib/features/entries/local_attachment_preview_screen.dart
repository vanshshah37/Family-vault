import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../services/local_attachment_store.dart';
import '../../services/vault_lock_controller.dart';

/// Displays decrypted bytes directly in the app. Closing or locking the
/// preview evicts its image and releases its byte buffer.
class LocalAttachmentPreviewScreen extends StatefulWidget {
  const LocalAttachmentPreviewScreen({super.key, required this.preview});

  final AttachmentPreview preview;

  @override
  State<LocalAttachmentPreviewScreen> createState() =>
      _LocalAttachmentPreviewScreenState();
}

class _LocalAttachmentPreviewScreenState
    extends State<LocalAttachmentPreviewScreen> {
  late final bool _isPdf = widget.preview.extension == 'pdf';
  late final MemoryImage? _image =
      _isPdf ? null : MemoryImage(widget.preview.bytes);
  bool _cleared = false;

  @override
  void initState() {
    super.initState();
    VaultLockController.instance.state.addListener(_onLock);
    _onLock();
  }

  void _onLock() {
    if (!_cleared &&
        VaultLockController.instance.state.value != VaultLockState.unlocked) {
      setState(_clear);
    }
  }

  void _clear() {
    if (_cleared) return;
    _cleared = true;
    _image?.evict();
    final bytes = widget.preview.bytes;
    bytes.fillRange(0, bytes.length, 0);
  }

  @override
  void dispose() {
    VaultLockController.instance.state.removeListener(_onLock);
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Attachment')),
      body: _cleared
          ? const Center(child: Text('Preview closed. Go back to reopen it.'))
          : _isPdf
              ? PdfViewer.data(widget.preview.bytes,
                  sourceName:
                      'local-preview-${identityHashCode(widget.preview.bytes)}')
              : Center(
                  child: InteractiveViewer(
                      child: Image(
                          image: _image!,
                          errorBuilder: (context, error, stack) =>
                              const Text('Could not preview this image.')))),
    );
  }
}
