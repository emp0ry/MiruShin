/// Shared by inbox filters and the opt-in device alert picker.
/// AIRING uses the episode scheduler and must never be polled a second time.
enum InboxGroup {
  titles('Titles'),
  social('Community'),
  forum('Forum'),
  submissions('Submissions');

  const InboxGroup(this.label);
  final String label;
}

enum InboxEvent {
  airing('AIRING', 'Episode aired', InboxGroup.titles),
  related('RELATED_MEDIA_ADDITION', 'Related title added', InboxGroup.titles),
  changed('MEDIA_DATA_CHANGE', 'Title updated', InboxGroup.titles),
  merged('MEDIA_MERGE', 'Titles merged', InboxGroup.titles),
  deleted('MEDIA_DELETION', 'Title removed', InboxGroup.titles),
  follower('FOLLOWING', 'New follower', InboxGroup.social),
  request('FOLLOW_REQUEST', 'Follow request', InboxGroup.social),
  accepted(
    'FOLLOW_REQUEST_ACCEPTED',
    'Follow request accepted',
    InboxGroup.social,
  ),
  message('ACTIVITY_MESSAGE', 'New message', InboxGroup.social),
  mention('ACTIVITY_MENTION', 'Activity mention', InboxGroup.social),
  reply('ACTIVITY_REPLY', 'Activity reply', InboxGroup.social),
  subscribed(
    'ACTIVITY_REPLY_SUBSCRIBED',
    'Reply to a followed activity',
    InboxGroup.social,
  ),
  like('ACTIVITY_LIKE', 'Activity like', InboxGroup.social),
  replyLike('ACTIVITY_REPLY_LIKE', 'Reply like', InboxGroup.social),
  thread(
    'THREAD_SUBSCRIBED',
    'New comment in a followed thread',
    InboxGroup.forum,
  ),
  commentReply('THREAD_COMMENT_REPLY', 'Forum reply', InboxGroup.forum),
  commentMention('THREAD_COMMENT_MENTION', 'Forum mention', InboxGroup.forum),
  commentLike('THREAD_COMMENT_LIKE', 'Comment like', InboxGroup.forum),
  threadLike('THREAD_LIKE', 'Thread like', InboxGroup.forum),
  titleSubmission(
    'MEDIA_SUBMISSION_UPDATE',
    'Title submission update',
    InboxGroup.submissions,
  ),
  characterSubmission(
    'CHARACTER_SUBMISSION_UPDATE',
    'Character submission update',
    InboxGroup.submissions,
  ),
  staffSubmission(
    'STAFF_SUBMISSION_UPDATE',
    'Staff submission update',
    InboxGroup.submissions,
  );

  const InboxEvent(this.code, this.label, this.group);
  final String code;
  final String label;
  final InboxGroup group;

  bool supports(String? media) =>
      media == null ||
      this == titleSubmission ||
      (group == InboxGroup.titles &&
          this != deleted &&
          (this != airing || media == 'ANIME'));

  static Set<InboxEvent> alerts(Iterable<String> codes) => {
    for (final event in values)
      if (event != airing && codes.contains(event.code)) event,
  };
}
