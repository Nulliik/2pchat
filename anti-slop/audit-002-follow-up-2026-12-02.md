# Follow-up: UI audit 002

Approved findings: 1 and 2.

- **Finding 1 fixed:** `SwipeReply` now dismisses incoming messages from logical start to end and outgoing messages from logical end to start. The reply icon follows the gesture edge. Reply still triggers without removing the message. Both one-to-one and group message rows pass their outgoing state.
- **Finding 2 fixed:** consecutive non-deleted, non-pending group posts with the same non-empty sender ID use tighter vertical spacing and softened adjoining corners. Sender changes, deleted posts, and pending posts remain separate. Timestamps, reactions, replies, and attachment bodies are unchanged.

Validation: `flutter analyze`, `flutter test` (65 tests passed, including new directional swipe coverage), and `git diff --check` passed. Device-level visual verification was not performed.
