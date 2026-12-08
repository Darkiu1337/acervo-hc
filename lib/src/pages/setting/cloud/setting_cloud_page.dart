import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:acervo_hc/src/config/ui_config.dart';
import 'package:acervo_hc/src/extension/widget_extension.dart';
import 'package:acervo_hc/src/service/google_sync_service.dart';
import 'package:acervo_hc/src/setting/google_sync_setting.dart';
import 'package:acervo_hc/src/utils/byte_util.dart';
import 'package:acervo_hc/src/utils/google_oauth_credentials.dart';
import 'package:acervo_hc/src/utils/snack_util.dart';
import 'package:acervo_hc/src/utils/toast_util.dart';
import 'package:acervo_hc/src/widget/eh_alert_dialog.dart';

class SettingCloudPage extends StatefulWidget {
  const SettingCloudPage({super.key});

  @override
  State<SettingCloudPage> createState() => _SettingCloudPageState();
}

class _SettingCloudPageState extends State<SettingCloudPage> {
  static const List<int> _intervalOptions = <int>[5, 15, 30, 60];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text('googleSync'.tr),
      ),
      body: Obx(
        () => ListView(
          padding: const EdgeInsets.only(top: 12, bottom: 32),
          children: <Widget>[
            _buildAccountCard(context),
            if (!googleSyncSetting.hasOAuthCredentials) _buildMissingCredentialsBanner(context),
            const SizedBox(height: 8),
            _buildSectionHeader(context, 'googleSyncAutoSection'.tr),
            _buildAutoSyncSwitch(),
            if (googleSyncSetting.autoSyncEnabled.isTrue) ...<Widget>[
              _buildSyncOnStartupSwitch(),
              _buildSyncIntervalTile(context),
            ],
            const Divider(height: 24),
            _buildSectionHeader(context, 'googleSyncCategoriesSection'.tr),
            _buildCategorySwitch(
              title: 'googleSyncCategorySettings'.tr,
              subtitle: 'googleSyncCategorySettingsHint'.tr,
              value: googleSyncSetting.syncAppSettings.value,
              onChanged: googleSyncSetting.saveSyncAppSettings,
            ),
            _buildCategorySwitch(
              title: 'googleSyncCategoryAccounts'.tr,
              subtitle: 'googleSyncCategoryAccountsHint'.tr,
              value: googleSyncSetting.syncAccountsAndCookies.value,
              onChanged: googleSyncSetting.saveSyncAccountsAndCookies,
            ),
            _buildCategorySwitch(
              title: 'googleSyncCategoryFavorites'.tr,
              subtitle: 'googleSyncCategoryFavoritesHint'.tr,
              value: googleSyncSetting.syncFavorites.value,
              onChanged: googleSyncSetting.saveSyncFavorites,
            ),
            _buildCategorySwitch(
              title: 'googleSyncCategoryAlreadyRead'.tr,
              subtitle: 'googleSyncCategoryAlreadyReadHint'.tr,
              value: googleSyncSetting.syncAlreadyRead.value,
              onChanged: googleSyncSetting.saveSyncAlreadyRead,
            ),
            _buildCategorySwitch(
              title: 'googleSyncCategoryReadProgress'.tr,
              subtitle: 'googleSyncCategoryReadProgressHint'.tr,
              value: googleSyncSetting.syncReadProgress.value,
              onChanged: googleSyncSetting.saveSyncReadProgress,
            ),
            _buildCategorySwitch(
              title: 'googleSyncCategoryHistory'.tr,
              subtitle: 'googleSyncCategoryHistoryHint'.tr,
              value: googleSyncSetting.syncHistory.value,
              onChanged: googleSyncSetting.saveSyncHistory,
            ),
            _buildCategorySwitch(
              title: 'googleSyncCategoryWatched'.tr,
              subtitle: 'googleSyncCategoryWatchedHint'.tr,
              value: googleSyncSetting.syncWatchedProgress.value,
              onChanged: googleSyncSetting.saveSyncWatchedProgress,
            ),
            _buildCategorySwitch(
              title: 'googleSyncCategorySearchAndBlock'.tr,
              subtitle: 'googleSyncCategorySearchAndBlockHint'.tr,
              value: googleSyncSetting.syncSearchAndBlockRules.value,
              onChanged: googleSyncSetting.saveSyncSearchAndBlockRules,
            ),
            const Divider(height: 24),
            _buildSectionHeader(context, 'googleSyncAdvancedSection'.tr),
            if (googleSyncSetting.isSignedIn) ...<Widget>[
              _buildForceUploadTile(context),
              _buildForceDownloadTile(context),
              _buildDeleteCloudBackupTile(context),
            ],
            _buildOAuthCredentialsTile(context),
          ],
        ).withListTileTheme(context),
      ),
    );
  }

  Widget _buildAccountCard(BuildContext context) {
    final bool signedIn = googleSyncSetting.isSignedIn;
    final GoogleSyncStatus status = googleSyncSetting.status.value;
    final bool signingIn = status == GoogleSyncStatus.signingIn;
    final bool syncing = status == GoogleSyncStatus.syncing;
    final DateTime? lastSync = googleSyncSetting.lastSyncTime.value;
    final int? fileSize = googleSyncSetting.remoteFileSizeBytes.value;
    final String? error = googleSyncSetting.lastSyncError.value;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      elevation: 0,
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                _buildAvatar(context, signedIn),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        signedIn
                            ? (googleSyncSetting.displayName.value?.isNotEmpty == true
                                ? googleSyncSetting.displayName.value!
                                : googleSyncSetting.email.value!)
                            : 'googleSyncTitle'.tr,
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        signedIn ? googleSyncSetting.email.value! : 'googleSyncDescription'.tr,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ),
                ),
                if (signedIn) _buildStatusBadge(context, status),
              ],
            ),
            if (signedIn && (lastSync != null || fileSize != null)) ...<Widget>[
              const SizedBox(height: 12),
              Wrap(
                spacing: 16,
                runSpacing: 4,
                children: <Widget>[
                  if (lastSync != null)
                    Text(
                      '${'googleSyncLastSync'.tr}: ${DateFormat('yyyy-MM-dd HH:mm:ss').format(lastSync)}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  if (fileSize != null)
                    Text(
                      '${'googleSyncBackupSize'.tr}: ${byte2String(fileSize.toDouble())}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                ],
              ),
            ],
            if (error != null && error.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: colorScheme.errorContainer.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  error,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onErrorContainer),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: <Widget>[
                if (!signedIn && !signingIn)
                  FilledButton.icon(
                    onPressed: _handleSignIn,
                    icon: const Icon(Icons.login, size: 18),
                    label: Text('googleSyncSignIn'.tr),
                  ),
                if (signingIn)
                  OutlinedButton.icon(
                    onPressed: googleSyncService.cancelSignIn,
                    icon: const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    label: Text('googleSyncCancelSignIn'.tr),
                  ),
                if (signedIn) ...<Widget>[
                  FilledButton.icon(
                    onPressed: syncing ? null : _handleSyncNow,
                    icon: syncing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync, size: 18),
                    label: Text(syncing ? 'googleSyncStatusSyncing'.tr : 'googleSyncSyncNow'.tr),
                  ),
                  OutlinedButton.icon(
                    onPressed: syncing ? null : () => _handleSignOut(context),
                    icon: const Icon(Icons.logout, size: 18),
                    label: Text('googleSyncSignOut'.tr),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAvatar(BuildContext context, bool signedIn) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String? photo = googleSyncSetting.photoUrl.value;
    if (signedIn && photo != null && photo.isNotEmpty) {
      return CircleAvatar(
        radius: 22,
        backgroundColor: colorScheme.primaryContainer,
        backgroundImage: NetworkImage(photo),
      );
    }
    if (signedIn) {
      final String initial = (googleSyncSetting.displayName.value?.isNotEmpty == true
              ? googleSyncSetting.displayName.value!
              : googleSyncSetting.email.value ?? 'G')
          .substring(0, 1)
          .toUpperCase();
      return CircleAvatar(
        radius: 22,
        backgroundColor: colorScheme.primaryContainer,
        child: Text(
          initial,
          style: TextStyle(color: colorScheme.onPrimaryContainer, fontWeight: FontWeight.bold),
        ),
      );
    }
    return CircleAvatar(
      radius: 22,
      backgroundColor: colorScheme.primaryContainer,
      child: Icon(Icons.cloud_sync, color: colorScheme.onPrimaryContainer),
    );
  }

  Widget _buildStatusBadge(BuildContext context, GoogleSyncStatus status) {
    final IconData icon;
    final Color color;
    switch (status) {
      case GoogleSyncStatus.syncing:
      case GoogleSyncStatus.signingIn:
        return const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case GoogleSyncStatus.success:
        icon = Icons.check_circle;
        color = Colors.green;
        break;
      case GoogleSyncStatus.error:
        icon = Icons.error;
        color = UIConfig.alertColor(context);
        break;
      case GoogleSyncStatus.idle:
        icon = Icons.cloud_done;
        color = Theme.of(context).colorScheme.primary;
        break;
    }
    return Icon(icon, color: color, size: 22);
  }

  Widget _buildMissingCredentialsBanner(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.secondaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.info_outline, color: colorScheme.onSecondaryContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'googleSyncMissingCredentialsBanner'.tr,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSecondaryContainer),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => _showOAuthCredentialsDialog(context),
            child: Text('googleSyncConfigureCredentials'.tr),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }

  Widget _buildAutoSyncSwitch() {
    return SwitchListTile(
      title: Text('googleSyncAutoEnabled'.tr),
      subtitle: Text('googleSyncAutoEnabledHint'.tr),
      value: googleSyncSetting.autoSyncEnabled.value,
      onChanged: googleSyncSetting.saveAutoSyncEnabled,
    );
  }

  Widget _buildSyncOnStartupSwitch() {
    return SwitchListTile(
      title: Text('googleSyncOnStartup'.tr),
      subtitle: Text('googleSyncOnStartupHint'.tr),
      value: googleSyncSetting.syncOnStartup.value,
      onChanged: googleSyncSetting.saveSyncOnStartup,
    );
  }

  Widget _buildSyncIntervalTile(BuildContext context) {
    final int current = _intervalOptions.contains(googleSyncSetting.autoSyncIntervalMinutes.value)
        ? googleSyncSetting.autoSyncIntervalMinutes.value
        : 15;
    return ListTile(
      title: Text('googleSyncInterval'.tr),
      subtitle: Text('googleSyncIntervalHint'.tr),
      trailing: DropdownButton<int>(
        value: current,
        underline: const SizedBox.shrink(),
        items: _intervalOptions
            .map(
              (int minutes) => DropdownMenuItem<int>(
                value: minutes,
                child: Text('$minutes ${'googleSyncMinutes'.tr}'),
              ),
            )
            .toList(),
        onChanged: (int? value) {
          if (value != null) {
            googleSyncSetting.saveAutoSyncIntervalMinutes(value);
          }
        },
      ),
    );
  }

  Widget _buildCategorySwitch({
    required String title,
    required String subtitle,
    required bool value,
    required Future<void> Function(bool) onChanged,
  }) {
    return SwitchListTile(
      title: Text(title),
      subtitle: Text(subtitle),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _buildForceUploadTile(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.cloud_upload_outlined),
      title: Text('googleSyncForceUpload'.tr),
      subtitle: Text('googleSyncForceUploadHint'.tr),
      enabled: !googleSyncService.isBusy,
      onTap: () => _handleForceUpload(context),
    );
  }

  Widget _buildForceDownloadTile(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.cloud_download_outlined),
      title: Text('googleSyncForceDownload'.tr),
      subtitle: Text('googleSyncForceDownloadHint'.tr),
      enabled: !googleSyncService.isBusy,
      onTap: () => _handleForceDownload(context),
    );
  }

  Widget _buildDeleteCloudBackupTile(BuildContext context) {
    return ListTile(
      leading: Icon(Icons.delete_forever_outlined, color: UIConfig.alertColor(context)),
      title: Text(
        'googleSyncDeleteCloud'.tr,
        style: TextStyle(color: UIConfig.alertColor(context)),
      ),
      subtitle: Text('googleSyncDeleteCloudHint'.tr),
      enabled: !googleSyncService.isBusy,
      onTap: () => _handleDeleteCloud(context),
    );
  }

  Widget _buildOAuthCredentialsTile(BuildContext context) {
    final String subtitle;
    if (!googleSyncSetting.hasClientId) {
      subtitle = 'googleSyncCredentialsNotConfigured'.tr;
    } else if (!googleSyncSetting.hasClientSecret) {
      subtitle = 'googleSyncCredentialsMissingSecret'.tr;
    } else if (googleSyncSetting.hasCustomCredentials || !googleSyncSetting.hasBuildInCredentials) {
      subtitle = 'googleSyncCredentialsCustomActive'.tr;
    } else {
      subtitle = 'googleSyncCredentialsBuildInActive'.tr;
    }

    return ListTile(
      leading: const Icon(Icons.vpn_key_outlined),
      title: Text('googleSyncOAuthCredentials'.tr),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: () => _showOAuthCredentialsDialog(context),
    );
  }

  Future<void> _handleSignIn() async {
    if (!googleSyncSetting.hasOAuthCredentials) {
      await _showOAuthCredentialsDialog(context);
      if (!googleSyncSetting.hasOAuthCredentials) {
        return;
      }
    }

    final GoogleSyncOperationResult result = await googleSyncService.signIn();
    if (result.success) {
      toast('googleSyncSuccess'.tr);
    } else if (result.errorMessage != null && result.errorMessage!.isNotEmpty) {
      snack('failed'.tr, result.errorMessage!);
    }
  }

  Future<void> _handleSyncNow() async {
    final GoogleSyncOperationResult result = await googleSyncService.syncNow();
    if (result.success) {
      toast('googleSyncSuccess'.tr);
    } else if (result.errorMessage != null && result.errorMessage!.isNotEmpty) {
      snack('failed'.tr, result.errorMessage!);
    }
  }

  Future<void> _handleSignOut(BuildContext context) async {
    final bool? confirmed = await Get.dialog<bool>(
      EHDialog(
        title: 'googleSyncSignOutConfirmTitle'.tr,
        content: 'googleSyncSignOutConfirmBody'.tr,
      ),
    );
    if (confirmed == true) {
      await googleSyncService.signOut();
      toast('success'.tr);
    }
  }

  Future<void> _handleForceUpload(BuildContext context) async {
    final bool? confirmed = await Get.dialog<bool>(
      EHDialog(
        title: 'googleSyncForceUpload'.tr,
        content: 'googleSyncForceUploadConfirm'.tr,
      ),
    );
    if (confirmed != true) {
      return;
    }

    final GoogleSyncOperationResult result = await googleSyncService.forceUpload();
    if (result.success) {
      toast('googleSyncSuccess'.tr);
    } else if (result.errorMessage != null) {
      snack('failed'.tr, result.errorMessage!);
    }
  }

  Future<void> _handleForceDownload(BuildContext context) async {
    final bool? confirmed = await Get.dialog<bool>(
      EHDialog(
        title: 'googleSyncForceDownload'.tr,
        content: 'googleSyncForceDownloadConfirm'.tr,
      ),
    );
    if (confirmed != true) {
      return;
    }

    final GoogleSyncOperationResult result = await googleSyncService.forceDownload();
    if (result.success) {
      toast('googleSyncSuccess'.tr);
    } else if (result.errorMessage != null) {
      snack('failed'.tr, result.errorMessage!);
    }
  }

  Future<void> _handleDeleteCloud(BuildContext context) async {
    final bool? confirmed = await Get.dialog<bool>(
      EHDialog(
        title: 'googleSyncDeleteCloud'.tr,
        content: 'googleSyncDeleteCloudConfirm'.tr,
      ),
    );
    if (confirmed != true) {
      return;
    }

    final GoogleSyncOperationResult result = await googleSyncService.deleteCloudBackup();
    if (result.success) {
      toast('success'.tr);
    } else if (result.errorMessage != null) {
      snack('failed'.tr, result.errorMessage!);
    }
  }

  Future<void> _showOAuthCredentialsDialog(BuildContext context) async {
    final bool? saved = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => const _OAuthCredentialsDialog(),
    );
    if (saved == true) {
      toast('saveSuccess'.tr);
    }
  }
}

/// Lets the user restore the OAuth client credentials of the app on a new
/// device by pasting the `client_secret_*.json` downloaded from Google Cloud
/// Console (or by importing the file directly).
class _OAuthCredentialsDialog extends StatefulWidget {
  const _OAuthCredentialsDialog();

  @override
  State<_OAuthCredentialsDialog> createState() => _OAuthCredentialsDialogState();
}

class _OAuthCredentialsDialogState extends State<_OAuthCredentialsDialog> {
  final TextEditingController _pasteCtrl = TextEditingController();
  late final TextEditingController _clientIdCtrl =
      TextEditingController(text: googleSyncSetting.customClientId.value);
  late final TextEditingController _secretCtrl =
      TextEditingController(text: googleSyncSetting.customClientSecret.value);

  bool _obscureSecret = true;
  bool _importing = false;
  String? _error;

  @override
  void dispose() {
    _pasteCtrl.dispose();
    _clientIdCtrl.dispose();
    _secretCtrl.dispose();
    super.dispose();
  }

  void _applyPastedText(String raw) {
    final GoogleOAuthCredentials credentials = GoogleOAuthCredentials.parse(raw);
    if (credentials.isEmpty) {
      setState(() => _error = 'googleSyncCredentialsPasteInvalid'.tr);
      return;
    }
    setState(() {
      if (credentials.hasClientId) {
        _clientIdCtrl.text = credentials.clientId;
      }
      if (credentials.hasClientSecret) {
        _secretCtrl.text = credentials.clientSecret;
      }
      _error = credentials.isComplete ? null : 'googleSyncClientSecretRequired'.tr;
    });
  }

  Future<void> _importJsonFile() async {
    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      final FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: true,
      );
      if (!mounted) {
        return;
      }
      final PlatformFile? file = (result == null || result.files.isEmpty) ? null : result.files.first;
      if (file == null) {
        return;
      }
      List<int>? bytes = file.bytes;
      final String? path = file.path;
      if (bytes == null && path != null) {
        bytes = await File(path).readAsBytes();
      }
      if (bytes == null) {
        setState(() => _error = 'googleSyncCredentialsPasteInvalid'.tr);
        return;
      }
      final String content = utf8.decode(bytes, allowMalformed: true);
      _pasteCtrl.text = content;
      _applyPastedText(content);
    } catch (_) {
      setState(() => _error = 'googleSyncCredentialsPasteInvalid'.tr);
    } finally {
      if (mounted) {
        setState(() => _importing = false);
      }
    }
  }

  Future<void> _save() async {
    // The secret may have been pasted as the whole JSON file, so parse the
    // field content before falling back to the raw text.
    GoogleOAuthCredentials parsed = GoogleOAuthCredentials.parse(_secretCtrl.text);
    if (!parsed.hasClientId || !parsed.hasClientSecret) {
      final GoogleOAuthCredentials combined =
          GoogleOAuthCredentials.parse('${_clientIdCtrl.text}\n${_secretCtrl.text}');
      if (combined.hasClientId) {
        parsed = GoogleOAuthCredentials(
          clientId: parsed.hasClientId ? parsed.clientId : combined.clientId,
          clientSecret: parsed.hasClientSecret ? parsed.clientSecret : combined.clientSecret,
        );
      }
    }

    final String clientId = _clientIdCtrl.text.trim().isNotEmpty ? _clientIdCtrl.text.trim() : parsed.clientId;
    final String clientSecret = parsed.hasClientSecret ? parsed.clientSecret : _secretCtrl.text.trim();

    if (clientId.isNotEmpty && clientSecret.isEmpty) {
      setState(() => _error = 'googleSyncClientSecretRequired'.tr);
      return;
    }

    await googleSyncSetting.saveCustomOAuthCredentials(
      clientId: clientId,
      clientSecret: clientSecret,
    );
    if (mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return AlertDialog(
      title: Text('googleSyncOAuthCredentials'.tr),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('googleSyncOAuthSetupHelp'.tr, style: theme.textTheme.bodySmall),
              const SizedBox(height: 16),
              TextField(
                controller: _pasteCtrl,
                minLines: 2,
                maxLines: 4,
                style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                decoration: InputDecoration(
                  labelText: 'googleSyncCredentialsPaste'.tr,
                  hintText: '{"installed":{"client_id":"...","client_secret":"..."}}',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    onPressed: _importing ? null : _importJsonFile,
                    icon: _importing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.file_open_outlined, size: 18),
                    label: Text('googleSyncImportJsonFile'.tr),
                  ),
                  TextButton(
                    onPressed: () => _applyPastedText(_pasteCtrl.text),
                    child: Text('googleSyncApplyPasted'.tr),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _clientIdCtrl,
                decoration: InputDecoration(
                  labelText: 'googleSyncClientId'.tr,
                  hintText: '1234567890-xxxx.apps.googleusercontent.com',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _secretCtrl,
                obscureText: _obscureSecret,
                decoration: InputDecoration(
                  labelText: 'googleSyncClientSecret'.tr,
                  hintText: 'GOCSPX-...',
                  border: const OutlineInputBorder(),
                  isDense: true,
                  suffixIcon: IconButton(
                    icon: Icon(_obscureSecret ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                    onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'googleSyncSecretOnlyOnceHint'.tr,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        if (googleSyncSetting.hasCustomCredentials)
          TextButton(
            onPressed: () async {
              await googleSyncSetting.saveCustomOAuthCredentials(clientId: '', clientSecret: '');
              if (mounted) {
                Navigator.of(context).pop(true);
              }
            },
            child: Text('googleSyncUseDefaultCredentials'.tr),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('cancel'.tr),
        ),
        FilledButton(
          onPressed: _save,
          child: Text('OK'.tr),
        ),
      ],
    );
  }
}
