enum TelegramAuthState {
  unconfigured('unconfigured'),
  loggedOut('logged_out'),
  connecting('connecting'),
  qrWaiting('qr_waiting'),
  codeSent('code_sent'),
  passwordRequired('password_required'),
  authorized('authorized'),
  error('error');

  const TelegramAuthState(this.value);
  final String value;
}

enum ChannelVisibility { visible, hidden, vault }

enum ChannelViewMode { feed, gallery }

enum TelegramMediaFilter { all, video, photo, file, audio, link }

class TelegramUser {
  const TelegramUser({
    this.id = 0,
    this.firstName = '',
    this.lastName = '',
    this.username = '',
    this.phoneMasked = '',
    this.avatarUrl = '',
  });

  final int id;
  final String firstName;
  final String lastName;
  final String username;
  final String phoneMasked;
  final String avatarUrl;

  factory TelegramUser.fromJson(Map<String, dynamic> json) => TelegramUser(
    id: json['id'] as int,
    firstName: json['firstName'] as String,
    lastName: json['lastName'] as String,
    username: json['username'] as String,
    phoneMasked: json['phoneMasked'] as String,
    avatarUrl: json['avatarUrl'] as String,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'firstName': firstName,
    'lastName': lastName,
    'username': username,
    'phoneMasked': phoneMasked,
    'avatarUrl': avatarUrl,
  };
}

class TelegramAuthStatus {
  const TelegramAuthStatus({
    this.state = TelegramAuthState.unconfigured,
    this.configured = false,
    this.connected = false,
    this.user,
    this.tokenUrl = '',
    this.expiresAt = 0,
    this.hint = '',
    this.error = '',
  });

  final TelegramAuthState state;
  final bool configured;
  final bool connected;
  final TelegramUser? user;
  final String tokenUrl;
  final int expiresAt;
  final String hint;
  final String error;

  factory TelegramAuthStatus.fromJson(Map<String, dynamic> json) =>
      TelegramAuthStatus(
        state: TelegramAuthState.values.singleWhere(
          (state) => state.value == json['state'],
        ),
        configured: json['configured'] as bool,
        connected: json['connected'] as bool,
        user: json['user'] == null
            ? null
            : TelegramUser.fromJson(
                Map<String, dynamic>.from(json['user'] as Map),
              ),
        tokenUrl: json['tokenUrl'] as String,
        expiresAt: json['expiresAt'] as int,
        hint: json['hint'] as String,
        error: json['error'] as String,
      );

  Map<String, dynamic> toJson() => {
    'state': state.value,
    'configured': configured,
    'connected': connected,
    'user': user?.toJson(),
    'tokenUrl': tokenUrl,
    'expiresAt': expiresAt,
    'hint': hint,
    'error': error,
  };
}

class TelegramChannel {
  const TelegramChannel({
    this.id = '',
    this.channelId = 0,
    this.accessHash = 0,
    this.title = '',
    this.username = '',
    this.about = '',
    this.participantsCount = 0,
    this.unreadCount = 0,
    this.readInboxMaxId = 0,
    this.topMessageId = 0,
    this.lastMessageDate = 0,
    this.lastMessagePreview = '',
    this.broadcast = false,
    this.megagroup = false,
    this.verified = false,
    this.restricted = false,
    this.isPrivate = false,
    this.avatarUrl = '',
  });

  final String id;
  final int channelId;
  final int accessHash;
  final String title;
  final String username;
  final String about;
  final int participantsCount;
  final int unreadCount;
  final int readInboxMaxId;
  final int topMessageId;
  final int lastMessageDate;
  final String lastMessagePreview;
  final bool broadcast;
  final bool megagroup;
  final bool verified;
  final bool restricted;
  final bool isPrivate;
  final String avatarUrl;

  TelegramChannel copyWith({
    String? title,
    String? username,
    String? avatarUrl,
    int? accessHash,
    int? topMessageId,
    int? lastMessageDate,
    int? unreadCount,
    bool? isPrivate,
  }) => TelegramChannel(
    id: id,
    channelId: channelId,
    accessHash: accessHash ?? this.accessHash,
    title: title ?? this.title,
    username: username ?? this.username,
    about: about,
    participantsCount: participantsCount,
    unreadCount: unreadCount ?? this.unreadCount,
    readInboxMaxId: readInboxMaxId,
    topMessageId: topMessageId ?? this.topMessageId,
    lastMessageDate: lastMessageDate ?? this.lastMessageDate,
    lastMessagePreview: lastMessagePreview,
    broadcast: broadcast,
    megagroup: megagroup,
    verified: verified,
    restricted: restricted,
    isPrivate: isPrivate ?? this.isPrivate,
    avatarUrl: avatarUrl ?? this.avatarUrl,
  );

  factory TelegramChannel.fromJson(Map<String, dynamic> json) =>
      TelegramChannel(
        id: json['id'] as String,
        channelId: json['channelId'] as int,
        accessHash: json['accessHash'] as int,
        title: json['title'] as String,
        username: json['username'] as String,
        about: json['about'] as String,
        participantsCount: json['participantsCount'] as int,
        unreadCount: json['unreadCount'] as int,
        readInboxMaxId: json['readInboxMaxId'] as int,
        topMessageId: json['topMessageId'] as int,
        lastMessageDate: json['lastMessageDate'] as int,
        lastMessagePreview: json['lastMessagePreview'] as String,
        broadcast: json['broadcast'] as bool,
        megagroup: json['megagroup'] as bool,
        verified: json['verified'] as bool,
        restricted: json['restricted'] as bool,
        isPrivate: json['isPrivate'] as bool,
        avatarUrl: json['avatarUrl'] as String,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'channelId': channelId,
    'accessHash': accessHash,
    'title': title,
    'username': username,
    'about': about,
    'participantsCount': participantsCount,
    'unreadCount': unreadCount,
    'readInboxMaxId': readInboxMaxId,
    'topMessageId': topMessageId,
    'lastMessageDate': lastMessageDate,
    'lastMessagePreview': lastMessagePreview,
    'broadcast': broadcast,
    'megagroup': megagroup,
    'verified': verified,
    'restricted': restricted,
    'isPrivate': isPrivate,
    'avatarUrl': avatarUrl,
  };
}

class MessageEntity {
  const MessageEntity({
    this.type = '',
    this.offset = 0,
    this.length = 0,
    this.url = '',
    this.language = '',
    this.userId = 0,
    this.documentId = 0,
    this.collapsed = false,
  });

  final String type;
  final int offset;
  final int length;
  final String url;
  final String language;
  final int userId;
  final int documentId;
  final bool collapsed;

  factory MessageEntity.fromJson(Map<String, dynamic> json) => MessageEntity(
    type: json['type'] as String,
    offset: json['offset'] as int,
    length: json['length'] as int,
    url: json['url'] as String? ?? '',
    language: json['language'] as String? ?? '',
    userId: json['userId'] as int? ?? 0,
    documentId: json['documentId'] as int? ?? 0,
    collapsed: json['collapsed'] as bool? ?? false,
  );

  Map<String, dynamic> toJson() => {
    'type': type,
    'offset': offset,
    'length': length,
    if (url != '') 'url': url,
    if (language != '') 'language': language,
    if (userId != 0) 'userId': userId,
    if (documentId != 0) 'documentId': documentId,
    if (collapsed != false) 'collapsed': collapsed,
  };
}

class ChannelMedia {
  const ChannelMedia({
    this.kind = '',
    this.mediaKey = '',
    this.thumbUrl = '',
    this.streamUrl = '',
    this.mimeType = '',
    this.fileName = '',
    this.fileSize = 0,
    this.width = 0,
    this.height = 0,
    this.duration = 0,
    this.supportsStreaming = false,
    this.spoiler = false,
  });

  final String kind;
  final String mediaKey;
  final String thumbUrl;
  final String streamUrl;
  final String mimeType;
  final String fileName;
  final int fileSize;
  final int width;
  final int height;
  final double duration;
  final bool supportsStreaming;
  final bool spoiler;

  ChannelMedia sanitizedForStorage() => ChannelMedia(
    kind: kind,
    mimeType: mimeType,
    fileName: fileName,
    fileSize: fileSize,
    width: width,
    height: height,
    duration: duration,
    supportsStreaming: supportsStreaming,
    spoiler: spoiler,
  );

  factory ChannelMedia.fromJson(Map<String, dynamic> json) => ChannelMedia(
    kind: json['kind'] as String,
    mediaKey: json['mediaKey'] as String,
    thumbUrl: json['thumbUrl'] as String,
    streamUrl: json['streamUrl'] as String,
    mimeType: json['mimeType'] as String,
    fileName: json['fileName'] as String,
    fileSize: json['fileSize'] as int,
    width: json['width'] as int,
    height: json['height'] as int,
    duration: (json['duration'] as num).toDouble(),
    supportsStreaming: json['supportsStreaming'] as bool,
    spoiler: json['spoiler'] as bool,
  );

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'mediaKey': mediaKey,
    'thumbUrl': thumbUrl,
    'streamUrl': streamUrl,
    'mimeType': mimeType,
    'fileName': fileName,
    'fileSize': fileSize,
    'width': width,
    'height': height,
    'duration': duration,
    'supportsStreaming': supportsStreaming,
    'spoiler': spoiler,
  };
}

class ChannelForward {
  const ChannelForward({
    this.title = '',
    this.username = '',
    this.channelId = 0,
    this.postId = 0,
    this.date = 0,
  });

  final String title;
  final String username;
  final int channelId;
  final int postId;
  final int date;

  factory ChannelForward.fromJson(Map<String, dynamic> json) => ChannelForward(
    title: json['title'] as String,
    username: json['username'] as String,
    channelId: json['channelId'] as int,
    postId: json['postId'] as int,
    date: json['date'] as int,
  );

  Map<String, dynamic> toJson() => {
    'title': title,
    'username': username,
    'channelId': channelId,
    'postId': postId,
    'date': date,
  };
}

class ChannelReply {
  const ChannelReply({
    this.messageId = 0,
    this.senderName = '',
    this.excerpt = '',
    this.hasMedia = false,
  });

  final int messageId;
  final String senderName;
  final String excerpt;
  final bool hasMedia;

  factory ChannelReply.fromJson(Map<String, dynamic> json) => ChannelReply(
    messageId: json['messageId'] as int,
    senderName: json['senderName'] as String,
    excerpt: json['excerpt'] as String,
    hasMedia: json['hasMedia'] as bool,
  );

  Map<String, dynamic> toJson() => {
    'messageId': messageId,
    'senderName': senderName,
    'excerpt': excerpt,
    'hasMedia': hasMedia,
  };
}

class ChannelLinkPreview {
  const ChannelLinkPreview({
    this.url = '',
    this.siteName = '',
    this.title = '',
    this.description = '',
    this.thumbUrl = '',
  });

  final String url;
  final String siteName;
  final String title;
  final String description;
  final String thumbUrl;

  ChannelLinkPreview sanitizedForStorage() => ChannelLinkPreview(
    url: url,
    siteName: siteName,
    title: title,
    description: description,
  );

  factory ChannelLinkPreview.fromJson(Map<String, dynamic> json) =>
      ChannelLinkPreview(
        url: json['url'] as String,
        siteName: json['siteName'] as String,
        title: json['title'] as String,
        description: json['description'] as String,
        thumbUrl: json['thumbUrl'] as String,
      );

  Map<String, dynamic> toJson() => {
    'url': url,
    'siteName': siteName,
    'title': title,
    'description': description,
    'thumbUrl': thumbUrl,
  };
}

class ChannelPollOption {
  const ChannelPollOption({
    this.text = '',
    this.voters = 0,
    this.chosen = false,
    this.correct = false,
  });

  final String text;
  final int voters;
  final bool chosen;
  final bool correct;

  factory ChannelPollOption.fromJson(Map<String, dynamic> json) =>
      ChannelPollOption(
        text: json['text'] as String,
        voters: json['voters'] as int,
        chosen: json['chosen'] as bool,
        correct: json['correct'] as bool,
      );

  Map<String, dynamic> toJson() => {
    'text': text,
    'voters': voters,
    'chosen': chosen,
    'correct': correct,
  };
}

class ChannelPoll {
  const ChannelPoll({
    this.question = '',
    this.totalVoters = 0,
    this.closed = false,
    this.quiz = false,
    this.options = const [],
  });

  final String question;
  final int totalVoters;
  final bool closed;
  final bool quiz;
  final List<ChannelPollOption> options;

  factory ChannelPoll.fromJson(Map<String, dynamic> json) => ChannelPoll(
    question: json['question'] as String,
    totalVoters: json['totalVoters'] as int,
    closed: json['closed'] as bool,
    quiz: json['quiz'] as bool,
    options: List.unmodifiable([
      for (final value in json['options'] as List? ?? const [])
        ChannelPollOption.fromJson(Map<String, dynamic>.from(value as Map)),
    ]),
  );

  Map<String, dynamic> toJson() => {
    'question': question,
    'totalVoters': totalVoters,
    'closed': closed,
    'quiz': quiz,
    'options': [for (final value in options) value.toJson()],
  };
}

class ChannelReaction {
  const ChannelReaction({
    this.emoticon = '',
    this.documentId = 0,
    this.count = 0,
    this.chosen = false,
  });

  final String emoticon;
  final int documentId;
  final int count;
  final bool chosen;

  factory ChannelReaction.fromJson(Map<String, dynamic> json) =>
      ChannelReaction(
        emoticon: json['emoticon'] as String,
        documentId: json['documentId'] as int? ?? 0,
        count: json['count'] as int,
        chosen: json['chosen'] as bool,
      );

  Map<String, dynamic> toJson() => {
    'emoticon': emoticon,
    if (documentId != 0) 'documentId': documentId,
    'count': count,
    'chosen': chosen,
  };
}

class ChannelMessage {
  const ChannelMessage({
    this.id = 0,
    this.channelId = 0,
    this.date = 0,
    this.editDate = 0,
    this.views = 0,
    this.forwards = 0,
    this.groupedId = 0,
    this.messageIds = const [],
    this.pinned = false,
    this.webUrl = '',
    this.text = '',
    this.entities = const [],
    this.forwardedFrom,
    this.replyTo,
    this.media = const [],
    this.linkPreview,
    this.poll,
    this.reactions = const [],
  });

  final int id;
  final int channelId;
  final int date;
  final int editDate;
  final int views;
  final int forwards;
  final int groupedId;
  final List<int> messageIds;
  final bool pinned;
  final String webUrl;
  final String text;
  final List<MessageEntity> entities;
  final ChannelForward? forwardedFrom;
  final ChannelReply? replyTo;
  final List<ChannelMedia> media;
  final ChannelLinkPreview? linkPreview;
  final ChannelPoll? poll;
  final List<ChannelReaction> reactions;

  ChannelMessage sanitizedForStorage() => ChannelMessage(
    id: id,
    channelId: channelId,
    date: date,
    editDate: editDate,
    views: views,
    forwards: forwards,
    groupedId: groupedId,
    messageIds: messageIds,
    pinned: pinned,
    webUrl: webUrl,
    text: text,
    entities: entities,
    forwardedFrom: forwardedFrom,
    replyTo: replyTo,
    media: List.unmodifiable([
      for (final item in media) item.sanitizedForStorage(),
    ]),
    linkPreview: linkPreview?.sanitizedForStorage(),
    poll: poll,
    reactions: reactions,
  );

  factory ChannelMessage.fromJson(Map<String, dynamic> json) => ChannelMessage(
    id: json['id'] as int,
    channelId: json['channelId'] as int,
    date: json['date'] as int,
    editDate: json['editDate'] as int,
    views: json['views'] as int,
    forwards: json['forwards'] as int,
    groupedId: json['groupedId'] as int,
    messageIds: List.unmodifiable([
      for (final value in json['messageIds'] as List? ?? const []) value as int,
    ]),
    pinned: json['pinned'] as bool,
    webUrl: json['webUrl'] as String,
    text: json['text'] as String,
    entities: List.unmodifiable([
      for (final value in json['entities'] as List? ?? const [])
        MessageEntity.fromJson(Map<String, dynamic>.from(value as Map)),
    ]),
    forwardedFrom: json['forwardedFrom'] == null
        ? null
        : ChannelForward.fromJson(
            Map<String, dynamic>.from(json['forwardedFrom'] as Map),
          ),
    replyTo: json['replyTo'] == null
        ? null
        : ChannelReply.fromJson(
            Map<String, dynamic>.from(json['replyTo'] as Map),
          ),
    media: List.unmodifiable([
      for (final value in json['media'] as List? ?? const [])
        ChannelMedia.fromJson(Map<String, dynamic>.from(value as Map)),
    ]),
    linkPreview: json['linkPreview'] == null
        ? null
        : ChannelLinkPreview.fromJson(
            Map<String, dynamic>.from(json['linkPreview'] as Map),
          ),
    poll: json['poll'] == null
        ? null
        : ChannelPoll.fromJson(Map<String, dynamic>.from(json['poll'] as Map)),
    reactions: List.unmodifiable([
      for (final value in json['reactions'] as List? ?? const [])
        ChannelReaction.fromJson(Map<String, dynamic>.from(value as Map)),
    ]),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'channelId': channelId,
    'date': date,
    'editDate': editDate,
    'views': views,
    'forwards': forwards,
    'groupedId': groupedId,
    'messageIds': messageIds,
    'pinned': pinned,
    'webUrl': webUrl,
    'text': text,
    'entities': [for (final value in entities) value.toJson()],
    'forwardedFrom': forwardedFrom?.toJson(),
    'replyTo': replyTo?.toJson(),
    'media': [for (final value in media) value.toJson()],
    'linkPreview': linkPreview?.toJson(),
    'poll': poll?.toJson(),
    'reactions': [for (final value in reactions) value.toJson()],
  };
}

class TelegramMessagesResult {
  const TelegramMessagesResult({
    this.items = const [],
    this.nextOffsetId = 0,
    this.hasMore = false,
  });

  final List<ChannelMessage> items;
  final int nextOffsetId;
  final bool hasMore;

  factory TelegramMessagesResult.fromJson(Map<String, dynamic> json) =>
      TelegramMessagesResult(
        items: List.unmodifiable([
          for (final value in json['items'] as List? ?? const [])
            ChannelMessage.fromJson(Map<String, dynamic>.from(value as Map)),
        ]),
        nextOffsetId: json['nextOffsetId'] as int,
        hasMore: json['hasMore'] as bool,
      );

  Map<String, dynamic> toJson() => {
    'items': [for (final value in items) value.toJson()],
    'nextOffsetId': nextOffsetId,
    'hasMore': hasMore,
  };
}

class TelegramDialogsResult {
  const TelegramDialogsResult({
    this.items = const [],
    this.hasMore = false,
    this.nextCursor,
  });

  final List<TelegramChannel> items;
  final bool hasMore;
  final TelegramDialogCursor? nextCursor;

  factory TelegramDialogsResult.fromJson(Map<String, dynamic> json) =>
      TelegramDialogsResult(
        items: List.unmodifiable([
          for (final value in json['items'] as List? ?? const [])
            TelegramChannel.fromJson(Map<String, dynamic>.from(value as Map)),
        ]),
        hasMore: json['hasMore'] as bool,
        nextCursor: json['nextCursor'] == null
            ? null
            : TelegramDialogCursor.fromJson(
                Map<String, dynamic>.from(json['nextCursor'] as Map),
              ),
      );

  Map<String, dynamic> toJson() => {
    'items': [for (final value in items) value.toJson()],
    'hasMore': hasMore,
    'nextCursor': nextCursor?.toJson(),
  };
}

class TelegramDialogCursor {
  const TelegramDialogCursor({
    this.offsetId = 0,
    this.offsetDate = 0,
    this.peerKind = '',
    this.peerId = 0,
    this.accessHash = 0,
    this.excludePinned = false,
  });

  final int offsetId;
  final int offsetDate;
  final String peerKind;
  final int peerId;
  final int accessHash;
  final bool excludePinned;

  @override
  bool operator ==(Object other) =>
      other is TelegramDialogCursor &&
      offsetId == other.offsetId &&
      offsetDate == other.offsetDate &&
      peerKind == other.peerKind &&
      peerId == other.peerId &&
      accessHash == other.accessHash &&
      excludePinned == other.excludePinned;

  @override
  int get hashCode => Object.hash(
    offsetId,
    offsetDate,
    peerKind,
    peerId,
    accessHash,
    excludePinned,
  );

  factory TelegramDialogCursor.fromJson(Map<String, dynamic> json) =>
      TelegramDialogCursor(
        offsetId: json['offsetId'] as int,
        offsetDate: json['offsetDate'] as int,
        peerKind: json['peerKind'] as String,
        peerId: json['peerId'] as int,
        accessHash: json['accessHash'] as int,
        excludePinned: json['excludePinned'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
    'offsetId': offsetId,
    'offsetDate': offsetDate,
    'peerKind': peerKind,
    'peerId': peerId,
    'accessHash': accessHash,
    'excludePinned': excludePinned,
  };
}

class TelegramResolvedChannel {
  const TelegramResolvedChannel({
    this.channel = const TelegramChannel(),
    this.messages = const [],
    this.joined = false,
    this.requestNeeded = false,
    this.inviteHash = '',
  });

  final TelegramChannel channel;
  final List<ChannelMessage> messages;
  final bool joined;
  final bool requestNeeded;
  final String inviteHash;

  factory TelegramResolvedChannel.fromJson(Map<String, dynamic> json) =>
      TelegramResolvedChannel(
        channel: TelegramChannel.fromJson(
          Map<String, dynamic>.from(json['channel'] as Map),
        ),
        messages: List.unmodifiable([
          for (final value in json['messages'] as List? ?? const [])
            ChannelMessage.fromJson(Map<String, dynamic>.from(value as Map)),
        ]),
        joined: json['joined'] as bool,
        requestNeeded: json['requestNeeded'] as bool,
        inviteHash: json['inviteHash'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
    'channel': channel.toJson(),
    'messages': [for (final value in messages) value.toJson()],
    'joined': joined,
    'requestNeeded': requestNeeded,
    if (inviteHash != '') 'inviteHash': inviteHash,
  };
}

class TelegramConnectionResult {
  const TelegramConnectionResult({
    required this.connected,
    required this.latencyMs,
    this.transport = '',
  });
  final bool connected;
  final int latencyMs;
  final String transport;
  factory TelegramConnectionResult.fromJson(Map<String, dynamic> json) =>
      TelegramConnectionResult(
        connected: json['connected'] as bool,
        latencyMs: json['latencyMs'] as int,
        transport: json['transport'] as String? ?? '',
      );
}

class TelegramSavedMedia {
  const TelegramSavedMedia({required this.file, required this.bytes});
  final String file;
  final int bytes;
  factory TelegramSavedMedia.fromJson(Map<String, dynamic> json) =>
      TelegramSavedMedia(
        file: json['file'] as String,
        bytes: json['bytes'] as int,
      );
}

class TelegramJoinResult {
  const TelegramJoinResult({
    required this.joined,
    required this.requestPending,
    required this.channel,
    this.channelId = 0,
  });
  final bool joined;
  final bool requestPending;
  final int channelId;
  final TelegramChannel? channel;
  factory TelegramJoinResult.fromJson(Map<String, dynamic> json) =>
      TelegramJoinResult(
        joined: json['joined'] as bool,
        requestPending: json['requestPending'] as bool,
        channelId: json['channelId'] as int? ?? 0,
        channel: json['joined'] as bool
            ? TelegramChannel.fromJson(json['channel'] as Map<String, dynamic>)
            : null,
      );
}

class ChannelGroup {
  const ChannelGroup({
    required this.id,
    required this.name,
    this.visible = true,
    this.order = 0,
  });
  final String id, name;
  final bool visible;
  final int order;
  ChannelGroup copyWith({String? name, bool? visible, int? order}) =>
      ChannelGroup(
        id: id,
        name: name ?? this.name,
        visible: visible ?? this.visible,
        order: order ?? this.order,
      );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'visible': visible,
    'order': order,
  };
  factory ChannelGroup.fromJson(Map<String, dynamic> json) {
    final group = ChannelGroup(
      id: json['id'] as String,
      name: json['name'] as String,
      visible: json['visible'] as bool,
      order: json['order'] as int,
    );
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(group.id) ||
        group.name.trim().isEmpty ||
        group.name.runes.length > 40) {
      throw const FormatException('Invalid Telegram group');
    }
    return group;
  }
}

class ChannelPreference {
  const ChannelPreference({
    this.subscription,
    this.visibility = ChannelVisibility.visible,
    this.groupId = '',
    this.alias = '',
    this.pinned = false,
    this.muted = false,
    this.order = 0,
    this.includeInAll = true,
    this.blurMedia = false,
    this.autoTranslate = false,
    this.defaultView = ChannelViewMode.feed,
    this.lastReadMessageId = 0,
  });
  final TelegramChannel? subscription;
  final ChannelVisibility visibility;
  final String groupId, alias;
  final bool pinned, muted, includeInAll, blurMedia, autoTranslate;
  final int order, lastReadMessageId;
  final ChannelViewMode defaultView;
  ChannelPreference copyWith({
    TelegramChannel? subscription,
    bool clearSubscription = false,
    ChannelVisibility? visibility,
    String? groupId,
    String? alias,
    bool? pinned,
    bool? muted,
    int? order,
    bool? includeInAll,
    bool? blurMedia,
    bool? autoTranslate,
    ChannelViewMode? defaultView,
    int? lastReadMessageId,
  }) => ChannelPreference(
    subscription: clearSubscription ? null : subscription ?? this.subscription,
    visibility: visibility ?? this.visibility,
    groupId: groupId ?? this.groupId,
    alias: alias ?? this.alias,
    pinned: pinned ?? this.pinned,
    muted: muted ?? this.muted,
    order: order ?? this.order,
    includeInAll: includeInAll ?? this.includeInAll,
    blurMedia: blurMedia ?? this.blurMedia,
    autoTranslate: autoTranslate ?? this.autoTranslate,
    defaultView: defaultView ?? this.defaultView,
    lastReadMessageId: lastReadMessageId ?? this.lastReadMessageId,
  );
  Map<String, dynamic> toJson() => {
    if (subscription case final channel?)
      'subscription': {...channel.toJson(), 'avatarUrl': ''},
    'visibility': visibility.name,
    'groupId': groupId,
    'alias': alias,
    'pinned': pinned,
    'muted': muted,
    'order': order,
    'includeInAll': includeInAll,
    'blurMedia': blurMedia,
    'autoTranslate': autoTranslate,
    'defaultView': defaultView.name,
    'lastReadMessageId': lastReadMessageId,
  };
  factory ChannelPreference.fromJson(Map<String, dynamic> json) {
    final value = ChannelPreference(
      subscription: json['subscription'] == null
          ? null
          : TelegramChannel.fromJson(
              Map<String, dynamic>.from(json['subscription'] as Map),
            ),
      visibility: ChannelVisibility.values.byName(json['visibility'] as String),
      groupId: json['groupId'] as String,
      alias: json['alias'] as String,
      pinned: json['pinned'] as bool,
      muted: json['muted'] as bool,
      order: json['order'] as int,
      includeInAll: json['includeInAll'] as bool,
      blurMedia: json['blurMedia'] as bool,
      autoTranslate: json['autoTranslate'] as bool,
      defaultView: ChannelViewMode.values.byName(json['defaultView'] as String),
      lastReadMessageId: json['lastReadMessageId'] as int,
    );
    if (value.alias.runes.length > 100 ||
        value.subscription != null &&
            (value.subscription!.channelId <= 0 ||
                value.subscription!.avatarUrl.isNotEmpty) ||
        value.lastReadMessageId < 0 ||
        value.groupId.isNotEmpty &&
            !RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(value.groupId)) {
      throw const FormatException('Invalid Telegram preference');
    }
    return value;
  }
}

class ChannelBookmark {
  const ChannelBookmark({required this.message, required this.createdAt});
  final ChannelMessage message;
  final int createdAt;
  String get id => '${message.channelId}:${message.id}';
  Map<String, dynamic> toJson() => {
    'message': message.toJson(),
    'createdAt': createdAt,
  };
  factory ChannelBookmark.fromJson(Map<String, dynamic> json) {
    final value = ChannelBookmark(
      message: ChannelMessage.fromJson(
        Map<String, dynamic>.from(json['message'] as Map),
      ),
      createdAt: json['createdAt'] as int,
    );
    if (value.message.channelId <= 0 ||
        value.message.id <= 0 ||
        value.message.messageIds.length > 100 ||
        value.message.messageIds.any((id) => id <= 0) ||
        value.createdAt < 0 ||
        value.message.media.any(
          (media) =>
              media.mediaKey.isNotEmpty ||
              media.thumbUrl.isNotEmpty ||
              media.streamUrl.isNotEmpty,
        ) ||
        (value.message.linkPreview?.thumbUrl.isNotEmpty ?? false)) {
      throw const FormatException('Invalid Telegram bookmark');
    }
    return value;
  }
}
