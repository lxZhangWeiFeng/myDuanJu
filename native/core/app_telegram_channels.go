package core

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/gotd/td/tg"
	"github.com/gotd/td/tgerr"
)

type telegramDialogCursor struct {
	OffsetID   int    `json:"offsetId"`
	OffsetDate int    `json:"offsetDate"`
	PeerKind   string `json:"peerKind"`
	PeerID     int64  `json:"peerId"`
	AccessHash int64  `json:"accessHash"`
}

type telegramChannelDetail struct {
	full    *tg.ChannelFull
	fetched time.Time
}

type telegramResolvedChannel struct {
	Channel       telegramChannel   `json:"channel"`
	Messages      []telegramMessage `json:"messages"`
	Joined        bool              `json:"joined"`
	RequestNeeded bool              `json:"requestNeeded"`
	InviteHash    string            `json:"inviteHash,omitempty"`
}

var telegramUsernamePattern = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_]{3,31}$`)
var telegramInvitePattern = regexp.MustCompile(`^[A-Za-z0-9_-]{8,256}$`)

func telegramParseTarget(target string) (username, invite string, err error) {
	target = strings.TrimSpace(target)
	if strings.HasPrefix(target, "@") {
		target = strings.TrimPrefix(target, "@")
	} else if strings.Contains(target, "/") || strings.Contains(target, ":") {
		if strings.HasPrefix(strings.ToLower(target), "t.me/") || strings.HasPrefix(strings.ToLower(target), "telegram.me/") {
			target = "https://" + target
		}
		parsed, parseErr := url.Parse(target)
		if parseErr != nil || parsed.Scheme != "https" || (!strings.EqualFold(parsed.Host, "t.me") && !strings.EqualFold(parsed.Host, "telegram.me")) || parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" {
			return "", "", errors.New("请输入 @username 或有效的 https://t.me/ 频道链接")
		}
		target = strings.Trim(parsed.Path, "/")
		if strings.HasPrefix(target, "s/") {
			target = strings.TrimPrefix(target, "s/")
		}
		if strings.HasPrefix(target, "joinchat/") {
			target = "+" + strings.TrimPrefix(target, "joinchat/")
		}
	}
	if strings.HasPrefix(target, "+") {
		invite = strings.TrimPrefix(target, "+")
		if !telegramInvitePattern.MatchString(invite) {
			return "", "", errors.New("Telegram 邀请链接无效")
		}
		return "", invite, nil
	}
	if !telegramUsernamePattern.MatchString(target) {
		return "", "", errors.New("Telegram 频道用户名无效")
	}
	return target, "", nil
}

func telegramInputChannel(channel *tg.Channel) *tg.InputChannel {
	return &tg.InputChannel{ChannelID: channel.ID, AccessHash: channel.AccessHash}
}
func telegramInputPeer(channel *tg.Channel) *tg.InputPeerChannel {
	return &tg.InputPeerChannel{ChannelID: channel.ID, AccessHash: channel.AccessHash}
}

func (manager *telegramManager) channelByID(ctx context.Context, api *tg.Client, id, accessHash int64) (*tg.Channel, error) {
	if id <= 0 {
		return nil, errors.New("Telegram channelId 无效")
	}
	manager.mu.Lock()
	channel, ok := manager.channels[id]
	manager.mu.Unlock()
	if ok {
		return channel, nil
	}
	if accessHash == 0 {
		return nil, errors.New("请先同步或解析频道以获取 accessHash")
	}
	result, err := api.ChannelsGetChannels(ctx, []tg.InputChannelClass{&tg.InputChannel{ChannelID: id, AccessHash: accessHash}})
	if err != nil {
		return nil, err
	}
	var chats []tg.ChatClass
	switch value := result.(type) {
	case *tg.MessagesChats:
		chats = value.Chats
	case *tg.MessagesChatsSlice:
		chats = value.Chats
	default:
		return nil, fmt.Errorf("Telegram 返回无效频道列表 %T", result)
	}
	manager.rememberEntities(ctx, chats, nil)
	manager.mu.Lock()
	channel, ok = manager.channels[id]
	manager.mu.Unlock()
	if !ok {
		return nil, errors.New("频道不可访问，或不是可读频道/超级群")
	}
	return channel, nil
}

func (manager *telegramManager) channelModel(ctx context.Context, api *tg.Client, channel *tg.Channel, fullInfo bool) (telegramChannel, error) {
	output := telegramChannel{ID: fmt.Sprintf("tg:%d", channel.ID), ChannelID: channel.ID, AccessHash: channel.AccessHash, Title: channel.Title, Username: channel.Username, ParticipantsCount: channel.ParticipantsCount, Broadcast: channel.Broadcast, Megagroup: channel.Megagroup, Verified: channel.Verified, Restricted: channel.Restricted, IsPrivate: channel.Username == ""}
	avatar, err := manager.channelAvatar(ctx, channel)
	if err != nil {
		return output, err
	}
	output.AvatarURL = avatar
	manager.mu.Lock()
	cached, ok := manager.details[channel.ID]
	manager.mu.Unlock()
	var full *tg.ChannelFull
	if ok && time.Since(cached.fetched) < time.Minute {
		full = cached.full
	} else if fullInfo {
		response, err := api.ChannelsGetFullChannel(ctx, telegramInputChannel(channel))
		if err != nil {
			return output, err
		}
		manager.rememberEntities(ctx, response.Chats, response.Users)
		var valid bool
		full, valid = response.FullChat.(*tg.ChannelFull)
		if !valid {
			return output, errors.New("Telegram 返回无效频道详情")
		}
		manager.mu.Lock()
		if ctx.Err() == nil && manager.run == ctx.Value(telegramRunContextKey{}) {
			manager.details[channel.ID] = telegramChannelDetail{full: full, fetched: time.Now()}
		}
		manager.mu.Unlock()
	}
	if full != nil {
		output.About, output.ParticipantsCount, output.UnreadCount, output.ReadInboxMaxID = full.About, full.ParticipantsCount, full.UnreadCount, full.ReadInboxMaxID
	}
	return output, nil
}

func telegramSamePeer(left, right tg.PeerClass) bool {
	switch left := left.(type) {
	case *tg.PeerChannel:
		right, ok := right.(*tg.PeerChannel)
		return ok && left.ChannelID == right.ChannelID
	case *tg.PeerUser:
		right, ok := right.(*tg.PeerUser)
		return ok && left.UserID == right.UserID
	case *tg.PeerChat:
		right, ok := right.(*tg.PeerChat)
		return ok && left.ChatID == right.ChatID
	default:
		return false
	}
}

func telegramCursorPeer(cursor telegramDialogCursor) (tg.InputPeerClass, error) {
	if cursor.OffsetID < 0 || cursor.OffsetDate < 0 || cursor.PeerID < 0 {
		return nil, errors.New("Telegram 会话分页游标无效")
	}
	switch cursor.PeerKind {
	case "":
		if cursor.PeerID == 0 {
			return &tg.InputPeerEmpty{}, nil
		}
	case "channel":
		if cursor.PeerID > 0 {
			return &tg.InputPeerChannel{ChannelID: cursor.PeerID, AccessHash: cursor.AccessHash}, nil
		}
	case "user":
		if cursor.PeerID > 0 {
			return &tg.InputPeerUser{UserID: cursor.PeerID, AccessHash: cursor.AccessHash}, nil
		}
	case "chat":
		if cursor.PeerID > 0 {
			return &tg.InputPeerChat{ChatID: cursor.PeerID}, nil
		}
	}
	return nil, errors.New("Telegram 会话分页游标无效")
}

func (manager *telegramManager) dialogs(ctx context.Context, input nativeInput) (telegramDialogsResult, error) {
	if input.Private {
		ctx = context.WithValue(ctx, telegramPrivateContextKey{}, true)
	}
	output := telegramDialogsResult{Items: []telegramChannel{}}
	limit := input.Limit
	if limit == 0 {
		limit = 100
	}
	if limit < 1 || limit > 100 {
		return output, errors.New("Telegram limit 应为 1 至 100")
	}
	cursor := input.Cursor
	peer, err := telegramCursorPeer(cursor)
	if err != nil {
		return output, err
	}
	err = manager.withAPI(ctx, true, func(ctx context.Context, run *telegramRun) error {
		seen := map[int64]bool{}
		for {
			result, err := run.api.MessagesGetDialogs(ctx, &tg.MessagesGetDialogsRequest{OffsetDate: cursor.OffsetDate, OffsetID: cursor.OffsetID, OffsetPeer: peer, Limit: limit, ExcludePinned: cursor.OffsetID != 0})
			if err != nil {
				return err
			}
			page, ok := result.AsModified()
			if !ok {
				return errors.New("Telegram 会话返回了意外的未修改响应")
			}
			manager.rememberEntities(ctx, page.GetChats(), page.GetUsers())
			messages := map[int64]map[int]*tg.Message{}
			for _, item := range page.GetMessages() {
				if message, ok := item.(*tg.Message); ok {
					if channel, ok := message.PeerID.(*tg.PeerChannel); ok {
						if messages[channel.ChannelID] == nil {
							messages[channel.ChannelID] = map[int]*tg.Message{}
						}
						messages[channel.ChannelID][message.ID] = message
					}
				}
			}
			var channels []*tg.Channel
			var dialogs []*tg.Dialog
			var last *tg.Dialog
			for _, item := range page.GetDialogs() {
				dialog, ok := item.(*tg.Dialog)
				if !ok {
					continue
				}
				last = dialog
				channelPeer, ok := dialog.Peer.(*tg.PeerChannel)
				if !ok {
					continue
				}
				manager.mu.Lock()
				channel, ok := manager.channels[channelPeer.ChannelID]
				manager.mu.Unlock()
				if !ok || channel.Left || !channel.Broadcast && !channel.Megagroup || seen[channel.ID] {
					continue
				}
				seen[channel.ID] = true
				channels = append(channels, channel)
				dialogs = append(dialogs, dialog)
			}
			models := make([]telegramChannel, len(channels))
			work, cancel := context.WithCancel(ctx)
			gate := make(chan struct{}, 4)
			var workers sync.WaitGroup
			var firstErr error
			var errorMu sync.Mutex
			for index, channel := range channels {
				workers.Add(1)
				go func(index int, channel *tg.Channel) {
					defer workers.Done()
					select {
					case <-work.Done():
						return
					case gate <- struct{}{}:
					}
					defer func() { <-gate }()
					model, err := manager.channelModel(work, run.api, channel, false)
					if err != nil {
						errorMu.Lock()
						if firstErr == nil {
							firstErr = err
							cancel()
						}
						errorMu.Unlock()
						return
					}
					dialog := dialogs[index]
					model.UnreadCount, model.ReadInboxMaxID, model.TopMessageID = dialog.UnreadCount, dialog.ReadInboxMaxID, dialog.TopMessage
					if message, ok := messages[channel.ID][dialog.TopMessage]; ok {
						model.LastMessageDate, model.LastMessagePreview = message.Date, message.Message
					}
					models[index] = model
				}(index, channel)
			}
			workers.Wait()
			cancel()
			if firstErr != nil {
				return firstErr
			}
			if err := ctx.Err(); err != nil {
				return err
			}
			output.Items = append(output.Items, models...)
			output.HasMore = len(page.GetDialogs()) >= limit
			if _, complete := result.(*tg.MessagesDialogs); complete {
				output.HasMore = false
			}
			if last == nil {
				output.HasMore = false
			}
			if !output.HasMore {
				output.NextCursor = nil
				return nil
			}
			next := telegramDialogCursor{OffsetID: last.TopMessage}
			for _, item := range page.GetMessages() {
				if item.GetID() == last.TopMessage {
					var messagePeer tg.PeerClass
					var date int
					switch message := item.(type) {
					case *tg.Message:
						messagePeer, date = message.PeerID, message.Date
					case *tg.MessageService:
						messagePeer, date = message.PeerID, message.Date
					}
					if telegramSamePeer(messagePeer, last.Peer) {
						next.OffsetDate = date
						break
					}
				}
			}
			switch value := last.Peer.(type) {
			case *tg.PeerChannel:
				manager.mu.Lock()
				channel, ok := manager.channels[value.ChannelID]
				manager.mu.Unlock()
				if !ok {
					return errors.New("Telegram 会话缺少频道访问凭据")
				}
				next.PeerKind, next.PeerID, next.AccessHash = "channel", channel.ID, channel.AccessHash
			case *tg.PeerUser:
				manager.mu.Lock()
				user, ok := manager.users[value.UserID]
				manager.mu.Unlock()
				if !ok {
					return errors.New("Telegram 会话缺少用户访问凭据")
				}
				next.PeerKind, next.PeerID, next.AccessHash = "user", user.ID, user.AccessHash
			case *tg.PeerChat:
				next.PeerKind, next.PeerID = "chat", value.ChatID
			default:
				return errors.New("Telegram 会话分页类型无效")
			}
			if next == cursor {
				return errors.New("Telegram 会话分页未前进")
			}
			output.NextCursor = &next
			if !input.All {
				return nil
			}
			cursor = next
			peer, err = telegramCursorPeer(cursor)
			if err != nil {
				return err
			}
		}
	})
	return output, err
}

func (manager *telegramManager) resolve(ctx context.Context, input nativeInput) (telegramResolvedChannel, error) {
	if input.Private {
		ctx = context.WithValue(ctx, telegramPrivateContextKey{}, true)
	}
	output := telegramResolvedChannel{Messages: []telegramMessage{}}
	username, invite, err := telegramParseTarget(input.Target)
	if err != nil {
		return output, err
	}
	err = manager.withAPI(ctx, true, func(ctx context.Context, run *telegramRun) error {
		var channel *tg.Channel
		if invite != "" {
			output.InviteHash = invite
			response, err := run.api.MessagesCheckChatInvite(ctx, invite)
			if err != nil {
				return err
			}
			switch value := response.(type) {
			case *tg.ChatInvite:
				output.Channel = telegramChannel{Title: value.Title, About: value.About, ParticipantsCount: value.ParticipantsCount, Broadcast: value.Broadcast, Megagroup: value.Megagroup, Verified: value.Verified, IsPrivate: !value.Public}
				if !value.Channel {
					return errors.New("邀请链接不是频道或超级群")
				}
				if photo, ok := value.Photo.(*tg.Photo); ok {
					item, err := manager.photoMedia(ctx, photo, false)
					if err != nil {
						return err
					}
					output.Channel.AvatarURL = item.ThumbURL
				}
				output.RequestNeeded = value.RequestNeeded
				return nil
			case *tg.ChatInviteAlready:
				var ok bool
				channel, ok = value.Chat.(*tg.Channel)
				if !ok {
					return errors.New("邀请链接不是频道或超级群")
				}
				output.Joined = true
			case *tg.ChatInvitePeek:
				var ok bool
				channel, ok = value.Chat.(*tg.Channel)
				if !ok {
					return errors.New("邀请链接不是频道或超级群")
				}
			default:
				return fmt.Errorf("Telegram 返回无效邀请预览 %T", response)
			}
			manager.rememberEntities(ctx, []tg.ChatClass{channel}, nil)
		} else {
			result, err := run.api.ContactsResolveUsername(ctx, &tg.ContactsResolveUsernameRequest{Username: username})
			if err != nil {
				return err
			}
			manager.rememberEntities(ctx, result.Chats, result.Users)
			peer, ok := result.Peer.(*tg.PeerChannel)
			if !ok {
				return errors.New("该用户名不是频道或超级群")
			}
			manager.mu.Lock()
			channel = manager.channels[peer.ChannelID]
			manager.mu.Unlock()
			if channel == nil {
				return errors.New("Telegram 未返回频道详情")
			}
			output.Joined = !channel.Left
		}
		model, err := manager.channelModel(ctx, run.api, channel, true)
		if err != nil {
			return err
		}
		output.Channel = model
		messages, err := manager.messagesWithAPI(ctx, run.api, channel, nativeInput{Limit: 3})
		if err != nil {
			return err
		}
		output.Messages = messages.Items
		return nil
	})
	return output, err
}

func (manager *telegramManager) join(ctx context.Context, input nativeInput) (any, error) {
	var username, invite string
	var joinedChannelID int64
	var err error
	if input.Target != "" {
		username, invite, err = telegramParseTarget(input.Target)
		if err != nil {
			return nil, err
		}
	}
	err = manager.withAPI(ctx, true, func(ctx context.Context, run *telegramRun) error {
		var result tg.MessagesChatInviteJoinResultClass
		var err error
		if invite != "" {
			result, err = run.api.MessagesImportChatInvite(ctx, invite)
		} else {
			var channel *tg.Channel
			if username != "" {
				peer, err := run.api.ContactsResolveUsername(ctx, &tg.ContactsResolveUsernameRequest{Username: username})
				if err != nil {
					return err
				}
				manager.rememberEntities(ctx, peer.Chats, peer.Users)
				channelPeer, ok := peer.Peer.(*tg.PeerChannel)
				if !ok {
					return errors.New("该用户名不是频道或超级群")
				}
				manager.mu.Lock()
				channel = manager.channels[channelPeer.ChannelID]
				manager.mu.Unlock()
				if channel == nil {
					return errors.New("Telegram 未返回频道访问凭据")
				}
			} else {
				channel, err = manager.channelByID(ctx, run.api, input.ChannelID, input.AccessHash)
				if err != nil {
					return err
				}
			}
			result, err = run.api.ChannelsJoinChannel(ctx, &tg.ChannelsJoinChannelRequest{Channel: telegramInputChannel(channel)})
			joinedChannelID = channel.ID
		}
		if err != nil {
			return err
		}
		switch value := result.(type) {
		case *tg.MessagesChatInviteJoinResultOk:
			var chats []tg.ChatClass
			switch updates := value.Updates.(type) {
			case *tg.Updates:
				chats = updates.Chats
				manager.rememberEntities(ctx, updates.Chats, updates.Users)
			case *tg.UpdatesCombined:
				chats = updates.Chats
				manager.rememberEntities(ctx, updates.Chats, updates.Users)
			}
			if joinedChannelID == 0 {
				for _, chat := range chats {
					if channel, ok := chat.(*tg.Channel); ok && !channel.Left {
						joinedChannelID = channel.ID
						break
					}
				}
			}
			if joinedChannelID == 0 {
				return errors.New("Telegram 未返回已加入频道的 channelId")
			}
			return nil
		default:
			return errors.New("Telegram 要求先完成频道加入验证")
		}
	})
	if tgerr.Is(err, "INVITE_REQUEST_SENT") {
		return map[string]any{"joined": false, "requestPending": true, "channelId": int64(0)}, nil
	}
	if err != nil {
		return nil, err
	}
	manager.mu.Lock()
	clear(manager.details)
	manager.mu.Unlock()
	return map[string]any{"joined": true, "requestPending": false, "channelId": joinedChannelID}, nil
}

func (manager *telegramManager) leave(ctx context.Context, input nativeInput) (bool, error) {
	err := manager.withAPI(ctx, true, func(ctx context.Context, run *telegramRun) error {
		channel, err := manager.channelByID(ctx, run.api, input.ChannelID, input.AccessHash)
		if err != nil {
			return err
		}
		_, err = run.api.ChannelsLeaveChannel(ctx, telegramInputChannel(channel))
		return err
	})
	if err == nil {
		manager.mu.Lock()
		delete(manager.channels, input.ChannelID)
		delete(manager.details, input.ChannelID)
		manager.mu.Unlock()
	}
	return err == nil, err
}

func telegramMessageFilter(name string) (tg.MessagesFilterClass, error) {
	switch name {
	case "", "all":
		return &tg.InputMessagesFilterEmpty{}, nil
	case "video":
		return &tg.InputMessagesFilterVideo{}, nil
	case "photo":
		return &tg.InputMessagesFilterPhotos{}, nil
	case "file":
		return &tg.InputMessagesFilterDocument{}, nil
	case "audio":
		return &tg.InputMessagesFilterMusic{}, nil
	case "link":
		return &tg.InputMessagesFilterURL{}, nil
	default:
		return nil, errors.New("Telegram mediaFilter 无效")
	}
}

func telegramUnpackMessages(response tg.MessagesMessagesClass) (tg.ModifiedMessagesMessages, error) {
	result, ok := response.AsModified()
	if !ok {
		return nil, errors.New("Telegram 消息返回意外的未修改响应")
	}
	return result, nil
}

func (manager *telegramManager) messages(ctx context.Context, input nativeInput) (telegramMessagesResult, error) {
	output := telegramMessagesResult{Items: []telegramMessage{}}
	err := manager.withAPI(ctx, true, func(ctx context.Context, run *telegramRun) error {
		channel, err := manager.channelByID(ctx, run.api, input.ChannelID, input.AccessHash)
		if err != nil {
			return err
		}
		output, err = manager.messagesWithAPI(ctx, run.api, channel, input)
		return err
	})
	return output, err
}

func (manager *telegramManager) messagesWithAPI(ctx context.Context, api *tg.Client, channel *tg.Channel, input nativeInput) (telegramMessagesResult, error) {
	if input.Private {
		ctx = context.WithValue(ctx, telegramPrivateContextKey{}, true)
	}
	output := telegramMessagesResult{Items: []telegramMessage{}}
	limit := input.Limit
	if limit == 0 {
		limit = 30
	}
	if limit < 1 || limit > 100 || input.OffsetID < 0 {
		return output, errors.New("Telegram 消息分页参数无效，limit 应为 1 至 100")
	}
	filter, err := telegramMessageFilter(input.MediaFilter)
	if err != nil {
		return output, err
	}
	query := strings.TrimSpace(input.Query)
	if hashtag := strings.TrimSpace(input.Hashtag); hashtag != "" {
		hashtag = "#" + strings.TrimPrefix(hashtag, "#")
		query = strings.TrimSpace(query + " " + hashtag)
	}
	var response tg.MessagesMessagesClass
	search := query != "" || input.MediaFilter != "" && input.MediaFilter != "all"
	if search {
		response, err = api.MessagesSearch(ctx, &tg.MessagesSearchRequest{Peer: telegramInputPeer(channel), Q: query, Filter: filter, OffsetID: input.OffsetID, Limit: limit})
	} else {
		response, err = api.MessagesGetHistory(ctx, &tg.MessagesGetHistoryRequest{Peer: telegramInputPeer(channel), OffsetID: input.OffsetID, Limit: limit})
	}
	if err != nil {
		return output, err
	}
	page, err := telegramUnpackMessages(response)
	if err != nil {
		return output, err
	}
	manager.rememberEntities(ctx, page.GetChats(), page.GetUsers())
	messages := map[int]*tg.Message{}
	groups := map[int64]bool{}
	raw := page.GetMessages()
	if input.MediaFilter == "audio" {
		response, err := api.MessagesSearch(ctx, &tg.MessagesSearchRequest{Peer: telegramInputPeer(channel), Q: query, Filter: &tg.InputMessagesFilterVoice{}, OffsetID: input.OffsetID, Limit: limit})
		if err != nil {
			return output, err
		}
		voice, err := telegramUnpackMessages(response)
		if err != nil {
			return output, err
		}
		manager.rememberEntities(ctx, voice.GetChats(), voice.GetUsers())
		raw = append(append([]tg.MessageClass{}, raw...), voice.GetMessages()...)
		sort.Slice(raw, func(i, j int) bool { return raw[i].GetID() > raw[j].GetID() })
		if len(raw) > limit {
			raw = raw[:limit]
		}
	}
	for index, item := range raw {
		id := item.GetID()
		if output.NextOffsetID == 0 || id < output.NextOffsetID {
			output.NextOffsetID = id
		}
		if message, ok := item.(*tg.Message); ok {
			messages[message.ID] = message
			if message.GroupedID != 0 && (search || index == 0 || index == len(raw)-1) {
				groups[message.GroupedID] = true
			}
		}
	}
	output.HasMore = len(raw) >= limit
	missing := map[int]bool{}
	for _, message := range messages {
		if groups[message.GroupedID] {
			for id := max(1, message.ID-9); id <= message.ID+9; id++ {
				if _, exists := messages[id]; !exists {
					missing[id] = true
				}
			}
		}
		if reply, ok := message.ReplyTo.(*tg.MessageReplyHeader); ok && reply.ReplyToMsgID > 0 {
			peer, same := reply.ReplyToPeerID.(*tg.PeerChannel)
			if reply.ReplyToPeerID == nil || same && peer.ChannelID == channel.ID {
				if _, exists := messages[reply.ReplyToMsgID]; !exists {
					missing[reply.ReplyToMsgID] = true
				}
			}
		}
	}
	ids := make([]int, 0, len(missing))
	for id := range missing {
		ids = append(ids, id)
	}
	sort.Ints(ids)
	replies := map[int]*tg.Message{}
	for id, message := range messages {
		replies[id] = message
	}
	for start := 0; start < len(ids); start += 100 {
		requests := make([]tg.InputMessageClass, 0, min(100, len(ids)-start))
		for _, id := range ids[start:min(start+100, len(ids))] {
			requests = append(requests, &tg.InputMessageID{ID: id})
		}
		response, err := api.ChannelsGetMessages(ctx, &tg.ChannelsGetMessagesRequest{Channel: telegramInputChannel(channel), ID: requests})
		if err != nil {
			return output, err
		}
		result, err := telegramUnpackMessages(response)
		if err != nil {
			return output, err
		}
		manager.rememberEntities(ctx, result.GetChats(), result.GetUsers())
		for _, item := range result.GetMessages() {
			if message, ok := item.(*tg.Message); ok {
				replies[message.ID] = message
				if message.GroupedID != 0 && groups[message.GroupedID] {
					messages[message.ID] = message
				}
			}
		}
	}
	ordered := make([]*tg.Message, 0, len(messages))
	for _, message := range messages {
		ordered = append(ordered, message)
	}
	sort.Slice(ordered, func(i, j int) bool { return ordered[i].ID > ordered[j].ID })
	parsed := make([]telegramMessage, 0, len(ordered))
	for _, message := range ordered {
		item, err := manager.parseMessage(ctx, channel, message, replies)
		if err != nil {
			return output, err
		}
		if input.MediaFilter != "" && input.MediaFilter != "all" && input.MediaFilter != "link" {
			media := make([]telegramMedia, 0, len(item.Media))
			for _, attachment := range item.Media {
				if attachment.Kind == input.MediaFilter || input.MediaFilter == "video" && attachment.Kind == "gif" || input.MediaFilter == "audio" && attachment.Kind == "voice" || input.MediaFilter == "file" && attachment.Kind == "document" {
					media = append(media, attachment)
				}
			}
			if len(media) == 0 {
				continue
			}
			item.Media = media
		}
		parsed = append(parsed, item)
	}
	output.Items = telegramMergeAlbums(parsed)
	return output, nil
}

func (manager *telegramManager) messagesByIDs(ctx context.Context, input nativeInput) ([]telegramMessage, error) {
	output := []telegramMessage{}
	if len(input.MessageIDs) == 0 || len(input.MessageIDs) > 100 {
		return output, errors.New("Telegram messageIds 数量应为 1 至 100")
	}
	if input.Private {
		ctx = context.WithValue(ctx, telegramPrivateContextKey{}, true)
	}
	requested := map[int]bool{}
	ids := make([]tg.InputMessageClass, 0, len(input.MessageIDs))
	for _, id := range input.MessageIDs {
		if id <= 0 {
			return output, errors.New("Telegram messageIds 必须为正整数")
		}
		if !requested[id] {
			requested[id] = true
			ids = append(ids, &tg.InputMessageID{ID: id})
		}
	}
	err := manager.withAPI(ctx, true, func(ctx context.Context, run *telegramRun) error {
		channel, err := manager.channelByID(ctx, run.api, input.ChannelID, input.AccessHash)
		if err != nil {
			return err
		}
		response, err := run.api.ChannelsGetMessages(ctx, &tg.ChannelsGetMessagesRequest{Channel: telegramInputChannel(channel), ID: ids})
		if err != nil {
			return err
		}
		page, err := telegramUnpackMessages(response)
		if err != nil {
			return err
		}
		manager.rememberEntities(ctx, page.GetChats(), page.GetUsers())
		replies := map[int]*tg.Message{}
		for _, item := range page.GetMessages() {
			if message, ok := item.(*tg.Message); ok && requested[message.ID] && telegramSamePeer(message.PeerID, &tg.PeerChannel{ChannelID: channel.ID}) {
				replies[message.ID] = message
			}
		}
		for _, message := range replies {
			item, err := manager.parseMessage(ctx, channel, message, replies)
			if err != nil {
				return err
			}
			output = append(output, item)
		}
		sort.Slice(output, func(i, j int) bool { return output[i].ID > output[j].ID })
		output = telegramMergeAlbums(output)
		return nil
	})
	return output, err
}

func (manager *telegramManager) markRead(ctx context.Context, input nativeInput) (bool, error) {
	if input.ChannelID <= 0 || input.MessageID < 0 {
		return false, errors.New("Telegram 已读游标无效")
	}

	err := manager.withAPI(ctx, true, func(ctx context.Context, run *telegramRun) error {
		channel, err := manager.channelByID(ctx, run.api, input.ChannelID, input.AccessHash)
		if err != nil {
			return err
		}
		_, err = run.api.ChannelsReadHistory(ctx, &tg.ChannelsReadHistoryRequest{Channel: telegramInputChannel(channel), MaxID: input.MessageID})
		return err
	})
	if err == nil {
		manager.mu.Lock()
		delete(manager.details, input.ChannelID)
		manager.mu.Unlock()
	}
	return err == nil, err
}
