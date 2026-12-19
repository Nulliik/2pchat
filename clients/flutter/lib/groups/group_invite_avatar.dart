import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../messenger/profile_dialog.dart';
import '../profile/picture_limits.dart';
import 'group_models.dart';

/// Shows the invite's checked avatar, or the usual initials placeholder.
class GroupInviteAvatar extends StatefulWidget {
  const GroupInviteAvatar({
    super.key,
    required this.invite,
    this.radius = 28,
  });

  final GroupInvite invite;
  final double radius;

  @override
  State<GroupInviteAvatar> createState() => _GroupInviteAvatarState();
}

class _GroupInviteAvatarState extends State<GroupInviteAvatar> {
  late final Future<Uint8List?> _avatar = _loadAvatar();

  Future<Uint8List?> _loadAvatar() async {
    if (widget.invite.avatar.isEmpty) return null;
    try {
      final bytes = base64Decode(widget.invite.avatar);
      return await pictureFits(bytes) ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _avatar,
    builder: (context, snapshot) => ProfileAvatar(
      name: widget.invite.title,
      avatar: snapshot.data,
      radius: widget.radius,
    ),
  );
}
