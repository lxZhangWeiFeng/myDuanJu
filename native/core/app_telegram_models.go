package core

type telegramCredentials struct {
	APIID   int    `json:"apiId"`
	APIHash string `json:"apiHash"`
}

type telegramUser struct {
	ID          int64  `json:"id"`
	FirstName   string `json:"firstName"`
	LastName    string `json:"lastName"`
	Username    string `json:"username"`
	PhoneMasked string `json:"phoneMasked"`
	AvatarURL   string `json:"avatarUrl"`
}

type telegramAuthStatus struct {
	State      string        `json:"state"`
	Configured bool          `json:"configured"`
	Connected  bool          `json:"connected"`
	User       *telegramUser `json:"user"`
	TokenURL   string        `json:"tokenUrl"`
	ExpiresAt  int64         `json:"expiresAt"`
	Hint       string        `json:"hint"`
	Error      string        `json:"error"`
}

type telegramChannel struct {
	ID                 string `json:"id"`
	ChannelID          int64  `json:"channelId"`
	AccessHash         int64  `json:"accessHash"`
	Title              string `json:"title"`
	Username           string `json:"username"`
	About              string `json:"about"`
	ParticipantsCount  int    `json:"participantsCount"`
	UnreadCount        int    `json:"unreadCount"`
	ReadInboxMaxID     int    `json:"readInboxMaxId"`
	TopMessageID       int    `json:"topMessageId"`
	LastMessageDate    int    `json:"lastMessageDate"`
	LastMessagePreview string `json:"lastMessagePreview"`
	Broadcast          bool   `json:"broadcast"`
	Megagroup          bool   `json:"megagroup"`
	Verified           bool   `json:"verified"`
	Restricted         bool   `json:"restricted"`
	IsPrivate          bool   `json:"isPrivate"`
	AvatarURL          string `json:"avatarUrl"`
}

type telegramEntity struct {
	Type       string `json:"type"`
	Offset     int    `json:"offset"`
	Length     int    `json:"length"`
	URL        string `json:"url,omitempty"`
	Language   string `json:"language,omitempty"`
	UserID     int64  `json:"userId,omitempty"`
	DocumentID int64  `json:"documentId,omitempty"`
	Collapsed  bool   `json:"collapsed,omitempty"`
}

type telegramMedia struct {
	Kind              string  `json:"kind"`
	MediaKey          string  `json:"mediaKey"`
	ThumbURL          string  `json:"thumbUrl"`
	StreamURL         string  `json:"streamUrl"`
	MimeType          string  `json:"mimeType"`
	FileName          string  `json:"fileName"`
	FileSize          int64   `json:"fileSize"`
	Width             int     `json:"width"`
	Height            int     `json:"height"`
	Duration          float64 `json:"duration"`
	SupportsStreaming bool    `json:"supportsStreaming"`
	Spoiler           bool    `json:"spoiler"`
}

type telegramForward struct {
	Title     string `json:"title"`
	Username  string `json:"username"`
	ChannelID int64  `json:"channelId"`
	PostID    int    `json:"postId"`
	Date      int    `json:"date"`
}

type telegramReply struct {
	MessageID  int    `json:"messageId"`
	SenderName string `json:"senderName"`
	Excerpt    string `json:"excerpt"`
	HasMedia   bool   `json:"hasMedia"`
}

type telegramLinkPreview struct {
	URL         string `json:"url"`
	SiteName    string `json:"siteName"`
	Title       string `json:"title"`
	Description string `json:"description"`
	ThumbURL    string `json:"thumbUrl"`
}

type telegramPollOption struct {
	Text    string `json:"text"`
	Voters  int    `json:"voters"`
	Chosen  bool   `json:"chosen"`
	Correct bool   `json:"correct"`
}

type telegramPoll struct {
	Question    string               `json:"question"`
	TotalVoters int                  `json:"totalVoters"`
	Closed      bool                 `json:"closed"`
	Quiz        bool                 `json:"quiz"`
	Options     []telegramPollOption `json:"options"`
}

type telegramReaction struct {
	Emoticon   string `json:"emoticon"`
	DocumentID int64  `json:"documentId,omitempty"`
	Count      int    `json:"count"`
	Chosen     bool   `json:"chosen"`
}

type telegramMessage struct {
	ID            int                  `json:"id"`
	ChannelID     int64                `json:"channelId"`
	Date          int                  `json:"date"`
	EditDate      int                  `json:"editDate"`
	Views         int                  `json:"views"`
	Forwards      int                  `json:"forwards"`
	GroupedID     int64                `json:"groupedId"`
	MessageIDs    []int                `json:"messageIds"`
	Pinned        bool                 `json:"pinned"`
	WebURL        string               `json:"webUrl"`
	Text          string               `json:"text"`
	Entities      []telegramEntity     `json:"entities"`
	ForwardedFrom *telegramForward     `json:"forwardedFrom"`
	ReplyTo       *telegramReply       `json:"replyTo"`
	Media         []telegramMedia      `json:"media"`
	LinkPreview   *telegramLinkPreview `json:"linkPreview"`
	Poll          *telegramPoll        `json:"poll"`
	Reactions     []telegramReaction   `json:"reactions"`
}

type telegramMessagesResult struct {
	Items        []telegramMessage `json:"items"`
	NextOffsetID int               `json:"nextOffsetId"`
	HasMore      bool              `json:"hasMore"`
}

type telegramDialogsResult struct {
	Items      []telegramChannel     `json:"items"`
	HasMore    bool                  `json:"hasMore"`
	NextCursor *telegramDialogCursor `json:"nextCursor"`
}
