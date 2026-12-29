import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:icarus/const/settings.dart';
import 'package:icarus/providers/folder_provider.dart';
import 'package:icarus/providers/library_workspace_provider.dart';
import 'package:icarus/services/stratdeck_publish_service.dart';
import 'package:icarus/widgets/loading_spinner.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

Future<void> showStratdeckPublishDialog(
  BuildContext context, {
  required Folder folder,
  required LibraryWorkspace store,
}) {
  return showShadDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => StratdeckPublishDialog(folder: folder, store: store),
  );
}

class StratdeckPublishDialog extends ConsumerStatefulWidget {
  const StratdeckPublishDialog({
    super.key,
    required this.folder,
    required this.store,
  });

  final Folder folder;
  final LibraryWorkspace store;

  @override
  ConsumerState<StratdeckPublishDialog> createState() =>
      _StratdeckPublishDialogState();
}

class _StratdeckPublishDialogState
    extends ConsumerState<StratdeckPublishDialog> {
  bool _running = false;
  bool _cancelled = false;
  String _status =
      'Renders all pages from the Attack and Defense subfolders and publishes '
      'them to Stratdeck (and Discord as a private category).';
  StratdeckPublishResult? _result;
  String? _error;

  Future<void> _startPublish() async {
    setState(() {
      _running = true;
      _cancelled = false;
      _error = null;
      _result = null;
      _status = 'Starting publish…';
    });

    try {
      final result = await publishFolderToStratdeck(
        ref,
        folder: widget.folder,
        store: widget.store,
        onProgress: (status) {
          if (!mounted) return;
          setState(() => _status = status);
        },
        isCancelled: () => _cancelled,
      );
      if (!mounted) return;
      setState(() {
        _running = false;
        _result = result;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _error = err.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final colors = Settings.tacticalVioletTheme;

    return ShadDialog(
      title: const Text('Publish to Stratdeck'),
      description: Text(widget.folder.name),
      actions: [
        if (_running)
          ShadButton.outline(
            onPressed: () {
              setState(() => _cancelled = true);
            },
            child: const Text('Cancel'),
          )
        else if (_result != null)
          ShadButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Done'),
          )
        else ...[
          ShadButton.outline(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          ShadButton(
            onPressed: _startPublish,
            child: const Text('Publish'),
          ),
        ],
      ],
      child: Material(
        color: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_running)
                Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: LoadingSpinner(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _status,
                        style: theme.textTheme.small.copyWith(
                          color: colors.foreground,
                        ),
                      ),
                    ),
                  ],
                )
              else if (_result != null) ...[
                Text(
                  'Published ${_result!.publishedCount} '
                  '${_result!.publishedCount == 1 ? 'strategy' : 'strategies'} '
                  'to Stratdeck (${_result!.visibility}).',
                  style: theme.textTheme.small.copyWith(
                    color: Settings.allyInk,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (_result!.discordError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Discord sync warning: ${_result!.discordError}',
                    style: theme.textTheme.small.copyWith(
                      color: colors.destructive,
                    ),
                  ),
                ] else if (_result!.discordSynced) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Discord category, channels, and #lineups synced.',
                    style: theme.textTheme.small.copyWith(
                      color: colors.mutedForeground,
                    ),
                  ),
                ],
              ] else if (_error != null)
                Text(
                  _error!,
                  style: theme.textTheme.small.copyWith(
                    color: colors.destructive,
                  ),
                )
              else
                Text(
                  _status,
                  style: theme.textTheme.small.copyWith(
                    color: colors.mutedForeground,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
