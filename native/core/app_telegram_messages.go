package core

import (
	"context"
	"fmt"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"unicode/utf16"

	"github.com/gotd/td/tg"
)

func telegramParseEntities(text string, entities []tg.MessageEntityClass) []telegramEntity {
	output := make([]telegramEntity, 0, len(entities))
	units := utf16.Encode([]rune(text))
	for _, entity := range entities {
		offset, length := entity.GetOffset(), entity.GetLength()
		if offset < 0 || length < 0 || offset > len(units) || length > len(units)-offset {
			continue
		}
		item := telegramEntity{Offset: offset, Length: length}
		switch value := entity.(type) {
		case *tg.MessageEntityBold:
			item.Type = "bold"
		case *tg.MessageEntityItalic:
			item.Type = "italic"
		case *tg.MessageEntityUnderline:
			item.Type = "underline"
		case *tg.MessageEntityStrike:
			item.Type = "strike"
		case *tg.MessageEntityCode:
			item.Type = "code"
		case *tg.MessageEntityPre:
			item.Type, item.Language = "pre", value.Language
		case *tg.MessageEntitySpoiler:
			item.Type = "spoiler"
		case *tg.MessageEntityTextURL:
			item.Type, item.URL = "text_url", value.URL
		case *tg.MessageEntityURL:
			item.Type = "url"
		case *tg.MessageEntityHashtag:
			item.Type = "hashtag"
		case *tg.MessageEntityMention:
			item.Type = "mention"
		case *tg.MessageEntityMentionName:
			item.Type, item.UserID = "mention_name", value.UserID
		case *tg.MessageEntityBlockquote:
			item.Type, item.Collapsed = "blockquote", value.Collapsed
		case *tg.MessageEntityEmail:
			item.Type = "email"
		case *tg.MessageEntityPhone:
			item.Type = "phone"
		case *tg.MessageEntityBotCommand:
			item.Type = "bot_command"
		case *tg.MessageEntityCashtag:
			item.Type = "cashtag"
		case *tg.MessageEntityBankCard:
			item.Type = "bank_card"
		case *tg.MessageEntityCustomEmoji:
			item.Type, item.DocumentID = "custom_emoji", value.DocumentID
		default:
			item.Type = "unknown"
		}
		output = append(output, item)
	}
	return output
}

func telegramMergeAlbums(messages []telegramMessage) []telegramMessage {
	output := make([]telegramMessage, 0, len(messages))
	type albumKey struct{ channelID, groupedID int64 }
	albums := map[albumKey][]telegramMessage{}
	for _, message := range messages {
		if message.GroupedID != 0 {
			key := albumKey{message.ChannelID, message.GroupedID}
			albums[key] = append(albums[key], message)
		}
	}
	for _, message := range messages {
		if message.GroupedID == 0 {
			output = append(output, message)
			continue
		}
		key := albumKey{message.ChannelID, message.GroupedID}
		album, exists := albums[key]
		if !exists {
			continue
		}
		delete(albums, key)
		if len(album) == 1 {
			output = append(output, message)
			continue
		}
		sort.SliceStable(album, func(i, j int) bool { return album[i].ID < album[j].ID })
		merged := album[len(album)-1]
		merged.Pinned, merged.EditDate, merged.WebURL = false, 0, album[0].WebURL
		merged.Text = ""
		merged.Media = make([]telegramMedia, 0, len(album))
		merged.MessageIDs = make([]int, 0, len(album))
		merged.Entities = []telegramEntity{}
		for _, item := range album {
			merged.Pinned = merged.Pinned || item.Pinned
			merged.EditDate = max(merged.EditDate, item.EditDate)
			if merged.ForwardedFrom == nil {
				merged.ForwardedFrom = item.ForwardedFrom
			}
			if merged.ReplyTo == nil {
				merged.ReplyTo = item.ReplyTo
			}
			if merged.LinkPreview == nil {
				merged.LinkPreview = item.LinkPreview
			}
			if len(merged.Reactions) == 0 {
				merged.Reactions = item.Reactions
			}
			merged.Views = max(merged.Views, item.Views)
			merged.Forwards = max(merged.Forwards, item.Forwards)
			merged.Media = append(merged.Media, item.Media...)
			merged.MessageIDs = append(merged.MessageIDs, item.MessageIDs...)
			if item.Text != "" {
				offset := len(utf16.Encode([]rune(merged.Text)))
				if merged.Text != "" {
					merged.Text += "\n"
					offset++
				}
				merged.Text += item.Text
				for _, entity := range item.Entities {
					entity.Offset += offset
					merged.Entities = append(merged.Entities, entity)
				}
			}
		}
		output = append(output, merged)
	}
	return output
}

func (manager *telegramManager) rememberEntities(ctx context.Context, chats []tg.ChatClass, users []tg.UserClass) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if ctx.Err() != nil || manager.run != ctx.Value(telegramRunContextKey{}) {
		return
	}
	for _, chat := range chats {
		if channel, ok := chat.(*tg.Channel); ok && !channel.Min {
			manager.channels[channel.ID] = channel
		}
	}
	for _, user := range users {
		if user, ok := user.(*tg.User); ok {
			manager.users[user.ID] = user
		}
	}
}

func (manager *telegramManager) peerName(peer tg.PeerClass) (string, string, int64) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	switch peer := peer.(type) {
	case *tg.PeerChannel:
		if channel, ok := manager.channels[peer.ChannelID]; ok {
			return channel.Title, channel.Username, channel.ID
		}
		return "", "", peer.ChannelID
	case *tg.PeerUser:
		if user, ok := manager.users[peer.UserID]; ok {
			return strings.TrimSpace(user.FirstName + " " + user.LastName), user.Username, 0
		}
	}
	return "", "", 0
}

func (manager *telegramManager) parseMessage(ctx context.Context, channel *tg.Channel, message *tg.Message, replies map[int]*tg.Message) (telegramMessage, error) {
	if err := ctx.Err(); err != nil {
		return telegramMessage{}, err
	}
	ctx = context.WithValue(ctx, telegramMediaSourceContextKey{}, telegramMediaSource{channelID: channel.ID, messageID: message.ID})
	entities := telegramParseEntities(message.Message, message.Entities)
	output := telegramMessage{ID: message.ID, ChannelID: channel.ID, Date: message.Date, EditDate: message.EditDate, Views: message.Views, Forwards: message.Forwards, GroupedID: message.GroupedID, Pinned: message.Pinned, Text: message.Message, Entities: entities, Media: []telegramMedia{}, Reactions: []telegramReaction{}, MessageIDs: []int{message.ID}}
	if channel.Username != "" {
		output.WebURL = fmt.Sprintf("https://t.me/%s/%d", channel.Username, message.ID)
	} else {
		output.WebURL = fmt.Sprintf("https://t.me/c/%d/%d", channel.ID, message.ID)
	}
	if message.FwdFrom.Date != 0 {
		forward := message.FwdFrom
		title, username, id := manager.peerName(forward.FromID)
		if forward.FromName != "" {
			title = forward.FromName
		}
		output.ForwardedFrom = &telegramForward{Title: title, Username: username, ChannelID: id, PostID: forward.ChannelPost, Date: forward.Date}
	}
	if reply, ok := message.ReplyTo.(*tg.MessageReplyHeader); ok {
		name, _, _ := manager.peerName(reply.ReplyFrom.FromID)
		if reply.ReplyFrom.FromName != "" {
			name = reply.ReplyFrom.FromName
		}
		preview := telegramReply{MessageID: reply.ReplyToMsgID, SenderName: name, Excerpt: reply.QuoteText, HasMedia: reply.ReplyMedia != nil}
		if replied, ok := replies[reply.ReplyToMsgID]; ok {
			if peer, ok := reply.ReplyToPeerID.(*tg.PeerChannel); reply.ReplyToPeerID == nil || (ok && peer.ChannelID == channel.ID) {
				if preview.SenderName == "" {
					preview.SenderName, _, _ = manager.peerName(replied.FromID)
				}
				if preview.Excerpt == "" {
					preview.Excerpt = replied.Message
				}
				preview.HasMedia = replied.Media != nil
			}
		}
		output.ReplyTo = &preview
	}
	switch media := message.Media.(type) {
	case *tg.MessageMediaPhoto:
		if photo, ok := media.Photo.(*tg.Photo); ok {
			item, err := manager.photoMedia(ctx, photo, media.Spoiler)
			if err != nil {
				return output, err
			}
			output.Media = append(output.Media, item)
		}
	case *tg.MessageMediaDocument:
		if document, ok := media.Document.(*tg.Document); ok {
			item, err := manager.documentMedia(ctx, document, media.Spoiler)
			if err != nil {
				return output, err
			}
			if cover, ok := media.VideoCover.(*tg.Photo); ok {
				photo, err := manager.photoMedia(ctx, cover, media.Spoiler)
				if err != nil {
					return output, err
				}
				item.ThumbURL = photo.StreamURL
			}
			output.Media = append(output.Media, item)
		}
	case *tg.MessageMediaWebPage:
		if page, ok := media.Webpage.(*tg.WebPage); ok {
			preview := &telegramLinkPreview{URL: page.URL, SiteName: page.SiteName, Title: page.Title, Description: page.Description}
			if photo, ok := page.Photo.(*tg.Photo); ok {
				item, err := manager.photoMedia(ctx, photo, false)
				if err != nil {
					return output, err
				}
				preview.ThumbURL = item.ThumbURL
			}
			output.LinkPreview = preview
		}
	case *tg.MessageMediaPoll:
		poll := &telegramPoll{Question: media.Poll.Question.Text, TotalVoters: media.Results.TotalVoters, Closed: media.Poll.Closed, Quiz: media.Poll.Quiz, Options: []telegramPollOption{}}
		for _, answer := range media.Poll.Answers {
			option := telegramPollOption{Text: answer.GetText().Text}
			if answer, ok := answer.(*tg.PollAnswer); ok {
				for _, result := range media.Results.Results {
					if string(result.Option) == string(answer.Option) {
						option.Voters, option.Chosen, option.Correct = result.Voters, result.Chosen, result.Correct
						break
					}
				}
			}
			poll.Options = append(poll.Options, option)
		}
		output.Poll = poll
	}
	for _, reaction := range message.Reactions.Results {
		item := telegramReaction{Count: reaction.Count}
		_, item.Chosen = reaction.GetChosenOrder()
		switch value := reaction.Reaction.(type) {
		case *tg.ReactionEmoji:
			item.Emoticon = value.Emoticon
		case *tg.ReactionCustomEmoji:
			item.DocumentID = value.DocumentID
		case *tg.ReactionPaid:
			item.Emoticon = "⭐"
		}
		output.Reactions = append(output.Reactions, item)
	}
	return output, nil
}

func telegramPhotoSize(size tg.PhotoSizeClass) (int, int, int64, []byte) {
	switch value := size.(type) {
	case *tg.PhotoSize:
		return value.W, value.H, int64(value.Size), nil
	case *tg.PhotoSizeProgressive:
		if len(value.Sizes) > 0 {
			return value.W, value.H, int64(value.Sizes[len(value.Sizes)-1]), nil
		}
	case *tg.PhotoCachedSize:
		return value.W, value.H, int64(len(value.Bytes)), value.Bytes
	}
	return 0, 0, 0, nil
}

func (manager *telegramManager) photoVariant(ctx context.Context, photo *tg.Photo, size tg.PhotoSizeClass) (string, string, int64, int, int, error) {
	width, height, length, data := telegramPhotoSize(size)
	name := fmt.Sprintf("photo-%d-%s.jpg", photo.ID, size.GetType())
	location := &tg.InputPhotoFileLocation{ID: photo.ID, AccessHash: photo.AccessHash, FileReference: photo.FileReference, ThumbSize: size.GetType()}
	key, address, err := manager.media.register(ctx, name, telegramMediaAsset{location: location, dc: photo.DCID, size: length, name: name, mime: "image/jpeg", image: true, data: data})
	return key, address, length, width, height, err
}

func (manager *telegramManager) photoMedia(ctx context.Context, photo *tg.Photo, spoiler bool) (telegramMedia, error) {
	var full, thumb tg.PhotoSizeClass
	var largest int64
	for _, size := range photo.Sizes {
		_, _, length, _ := telegramPhotoSize(size)
		if length <= 0 {
			continue
		}
		if full == nil || length > largest {
			full, largest = size, length
		}
		if thumb == nil {
			thumb = size
		} else {
			_, _, smallest, _ := telegramPhotoSize(thumb)
			if length < smallest {
				thumb = size
			}
		}
	}
	output := telegramMedia{Kind: "photo", MimeType: "image/jpeg", FileName: fmt.Sprintf("photo-%d.jpg", photo.ID), Spoiler: spoiler}
	if full == nil {
		return output, fmt.Errorf("Telegram 图片 %d 缺少可下载尺寸", photo.ID)
	}
	key, address, length, width, height, err := manager.photoVariant(ctx, photo, full)
	if err != nil {
		return output, err
	}
	output.MediaKey, output.StreamURL, output.ThumbURL, output.FileSize, output.Width, output.Height = key, address, address, length, width, height
	if thumb != full {
		_, thumbnail, _, _, _, err := manager.photoVariant(ctx, photo, thumb)
		if err != nil {
			return output, err
		}
		output.ThumbURL = thumbnail
	}
	return output, nil
}

func (manager *telegramManager) documentMedia(ctx context.Context, document *tg.Document, spoiler bool) (telegramMedia, error) {
	output := telegramMedia{Kind: "document", MimeType: document.MimeType, FileSize: document.Size, Spoiler: spoiler}
	animated, sticker := false, false
	for _, attribute := range document.Attributes {
		switch value := attribute.(type) {
		case *tg.DocumentAttributeFilename:
			output.FileName = filepath.Base(strings.ReplaceAll(value.FileName, "\\", "/"))
		case *tg.DocumentAttributeImageSize:
			output.Width, output.Height = value.W, value.H
		case *tg.DocumentAttributeVideo:
			output.Kind, output.Width, output.Height, output.Duration, output.SupportsStreaming = "video", value.W, value.H, value.Duration, value.SupportsStreaming
		case *tg.DocumentAttributeAnimated:
			animated = true
		case *tg.DocumentAttributeAudio:
			output.Kind, output.Duration = "audio", float64(value.Duration)
			if value.Voice {
				output.Kind = "voice"
			}
		case *tg.DocumentAttributeSticker, *tg.DocumentAttributeCustomEmoji:
			sticker = true
		}
	}
	if animated || document.MimeType == "image/gif" {
		output.Kind = "gif"
	}
	if sticker {
		output.Kind = "sticker"
	}
	if output.FileName == "" || output.FileName == "." || output.FileName == ".." {
		output.FileName = "telegram-" + strconv.FormatInt(document.ID, 10)
	}
	if output.MimeType == "" {
		output.MimeType = "application/octet-stream"
	}
	location := &tg.InputDocumentFileLocation{ID: document.ID, AccessHash: document.AccessHash, FileReference: document.FileReference}
	key, address, err := manager.media.register(ctx, fmt.Sprintf("document-%d", document.ID), telegramMediaAsset{location: location, dc: document.DCID, size: document.Size, name: output.FileName, mime: output.MimeType})
	if err != nil {
		return output, err
	}
	output.MediaKey, output.StreamURL = key, address
	var thumb tg.PhotoSizeClass
	var largest, largestArea int64
	for _, size := range document.Thumbs {
		width, height, length, _ := telegramPhotoSize(size)
		if length <= 0 {
			continue
		}
		area := int64(width) * int64(height)
		if thumb == nil || area > largestArea || area == largestArea && length > largest {
			thumb, largest, largestArea = size, length, area
		}
	}
	if thumb != nil {
		_, _, length, data := telegramPhotoSize(thumb)
		name := fmt.Sprintf("document-%d-%s.jpg", document.ID, thumb.GetType())
		location := &tg.InputDocumentFileLocation{ID: document.ID, AccessHash: document.AccessHash, FileReference: document.FileReference, ThumbSize: thumb.GetType()}
		_, thumbnail, err := manager.media.register(ctx, name, telegramMediaAsset{location: location, dc: document.DCID, size: length, name: name, mime: "image/jpeg", image: true, data: data})
		if err != nil {
			return output, err
		}
		output.ThumbURL = thumbnail
	}
	return output, nil
}

func (manager *telegramManager) userAvatar(ctx context.Context, user *tg.User) (string, error) {
	photo, ok := user.Photo.(*tg.UserProfilePhoto)
	if !ok {
		return "", nil
	}
	name := fmt.Sprintf("user-%d-%d.jpg", user.ID, photo.PhotoID)
	location := &tg.InputPeerPhotoFileLocation{Peer: &tg.InputPeerUser{UserID: user.ID, AccessHash: user.AccessHash}, PhotoID: photo.PhotoID}
	_, address, err := manager.media.register(ctx, name, telegramMediaAsset{location: location, dc: photo.DCID, name: name, mime: "image/jpeg", image: true})
	return address, err
}

func (manager *telegramManager) channelAvatar(ctx context.Context, channel *tg.Channel) (string, error) {
	photo, ok := channel.Photo.(*tg.ChatPhoto)
	if !ok {
		return "", nil
	}
	name := fmt.Sprintf("channel-%d-%d.jpg", channel.ID, photo.PhotoID)
	location := &tg.InputPeerPhotoFileLocation{Peer: &tg.InputPeerChannel{ChannelID: channel.ID, AccessHash: channel.AccessHash}, PhotoID: photo.PhotoID}
	_, address, err := manager.media.register(ctx, name, telegramMediaAsset{location: location, dc: photo.DCID, name: name, mime: "image/jpeg", image: true})
	return address, err
}
