package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/gotd/td/telegram"
	"github.com/gotd/td/telegram/auth"
	"github.com/gotd/td/telegram/auth/qrlogin"
	"github.com/gotd/td/telegram/dcs"
	"github.com/gotd/td/tg"
	"github.com/gotd/td/tgerr"
)

type telegramRunContextKey struct{}

type telegramAuthenticator interface {
	SendCode(context.Context, string, auth.SendCodeOptions) (tg.AuthSentCodeClass, error)
	SignIn(context.Context, string, string, string) (*tg.AuthAuthorization, error)
	Password(context.Context, string) (*tg.AuthAuthorization, error)
}

type telegramRun struct {
	ctx      context.Context
	cancel   context.CancelFunc
	ready    chan struct{}
	done     chan struct{}
	client   *telegram.Client
	api      *tg.Client
	auth     telegramAuthenticator
	qr       qrlogin.QR
	fileDC   func(context.Context, int) (tg.Invoker, error)
	loggedIn qrlogin.LoggedIn
	err      error
}

type telegramManager struct {
	engine      *nativeEngine
	operationMu sync.Mutex
	mu          sync.Mutex
	directory   string
	credentials telegramCredentials
	storage     telegramSessionStorage
	status      telegramAuthStatus
	maintaining bool
	run         *telegramRun
	qrCancel    context.CancelFunc
	qrDone      chan struct{}
	phone       string
	codeHash    string
	details     map[int64]telegramChannelDetail
	channels    map[int64]*tg.Channel
	users       map[int64]*tg.User
	media       *telegramMediaCache
}

var telegramPhonePattern = regexp.MustCompile(`^\+[1-9][0-9]{5,14}$`)

func newTelegramManager(engine *nativeEngine) (*telegramManager, error) {
	directory := filepath.Join(engine.directory, "telegram")
	if err := telegramPrivateDirectory(directory); err != nil {
		return nil, err
	}
	credentials, err := telegramLoadCredentials(directory)
	if err != nil {
		credentials = telegramCredentials{}
	}
	manager := &telegramManager{engine: engine, directory: directory, credentials: credentials, details: map[int64]telegramChannelDetail{}, channels: map[int64]*tg.Channel{}, users: map[int64]*tg.User{}}
	manager.storage.path = filepath.Join(directory, "session.json")
	manager.status = telegramAuthStatus{State: "unconfigured", Configured: credentials.APIID != 0}
	if manager.status.Configured {
		manager.status.State = "logged_out"
	}
	if err != nil {
		manager.status.State, manager.status.Error = "error", err.Error()
	}
	manager.media = newTelegramMediaCache(manager)
	return manager, nil
}

func (manager *telegramManager) snapshot() telegramAuthStatus {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	status := manager.status
	if status.User != nil {
		user := *status.User
		status.User = &user
	}
	return status
}

func (manager *telegramManager) setUserLocked(user *tg.User) {
	phone := user.Phone
	if len(phone) > 4 {
		phone = strings.Repeat("*", len(phone)-4) + phone[len(phone)-4:]
	} else if phone != "" {
		phone = strings.Repeat("*", len(phone))
	}
	manager.status = telegramAuthStatus{State: "authorized", Configured: true, Connected: true, User: &telegramUser{ID: user.ID, FirstName: user.FirstName, LastName: user.LastName, Username: user.Username, PhoneMasked: phone}}
	manager.users[user.ID] = user
	manager.phone, manager.codeHash = "", ""
}

func (manager *telegramManager) startLocked() *telegramRun {
	ctx, cancel := context.WithCancel(context.Background())
	run := &telegramRun{ctx: ctx, cancel: cancel, ready: make(chan struct{}), done: make(chan struct{})}
	dispatcher := tg.NewUpdateDispatcher()
	run.loggedIn = qrlogin.OnLoginToken(dispatcher)
	manager.run = run
	manager.status.Connected, manager.status.Error = false, ""
	if manager.status.User == nil {
		manager.status.State = "connecting"
	} else {
		manager.status.State = "authorized"
	}
	run.client = telegram.NewClient(manager.credentials.APIID, manager.credentials.APIHash, telegram.Options{
		SessionStorage: &manager.storage,
		Resolver:       dcs.Plain(dcs.PlainOptions{Dial: telegramDial(manager.engine.downloader.proxyRouter)}),
		UpdateHandler:  dispatcher,
		OnConnectionState: func(state telegram.ConnectionState) {
			manager.mu.Lock()
			defer manager.mu.Unlock()
			if manager.run == run {
				manager.status.Connected = state == telegram.ConnectionStateReady
			}
		},
		OnAuthLost: func(ctx context.Context, err error) error {
			manager.onAuthLost(run, err)
			return nil
		},
	})
	run.api = run.client.API()
	run.auth = run.client.Auth()
	run.qr = run.client.QR()
	run.fileDC = run.client.FileDC
	go func() {
		defer close(run.done)
		ready := false
		err := run.client.Run(ctx, func(ctx context.Context) error {
			status, err := run.client.Auth().Status(ctx)
			manager.mu.Lock()
			if manager.run == run {
				if err != nil {
					manager.status.Error = err.Error()
					if manager.status.User == nil {
						manager.status.State = "error"
					}
				} else if status.Authorized {
					manager.setUserLocked(status.User)
				} else {
					manager.status = telegramAuthStatus{State: "logged_out", Configured: true, Connected: true}
				}
			}
			run.err = err
			close(run.ready)
			ready = true
			manager.mu.Unlock()
			if err != nil {
				return err
			}
			<-ctx.Done()
			return ctx.Err()
		})
		manager.mu.Lock()
		defer manager.mu.Unlock()
		if !ready {
			run.err = err
			close(run.ready)
		}
		if manager.run == run {
			manager.status.Connected = false
			if err != nil && !errors.Is(err, context.Canceled) {
				manager.status.Error = err.Error()
				if manager.status.User == nil {
					manager.status.State = "error"
				}
			}
		}
	}()
	return run
}

func (manager *telegramManager) onAuthLost(run *telegramRun, err error) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.run != run {
		return
	}
	manager.status = telegramAuthStatus{State: "logged_out", Configured: true, Connected: true, Error: err.Error()}
	clear(manager.channels)
	clear(manager.users)
	clear(manager.details)
	manager.media.clearMemory()
}

func (manager *telegramManager) ensure(ctx context.Context) (*telegramRun, error) {
	manager.mu.Lock()
	if manager.maintaining {
		manager.mu.Unlock()
		return nil, errors.New("Telegram 连接正在重置，请重试")
	}
	if !manager.status.Configured {
		manager.mu.Unlock()
		return nil, errors.New("请先配置 Telegram API 凭据")
	}
	run := manager.run
	if run != nil {
		select {
		case <-run.done:
			run.cancel()
			manager.run = nil
			run = nil
		default:
		}
	}
	if run == nil {
		run = manager.startLocked()
	}
	manager.mu.Unlock()
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-run.ready:
		if run.err != nil {
			return nil, run.err
		}
		return run, nil
	}
}

func (manager *telegramManager) withAPI(ctx context.Context, authorized bool, call func(context.Context, *telegramRun) error) error {
	run, err := manager.ensure(ctx)
	if err != nil {
		return err
	}
	if authorized && manager.snapshot().State != "authorized" {
		return errors.New("请先登录 Telegram")
	}
	work, cancel := context.WithCancel(ctx)
	defer cancel()
	stop := context.AfterFunc(run.ctx, cancel)
	defer stop()
	if err := work.Err(); err != nil {
		return err
	}
	work = context.WithValue(work, telegramRunContextKey{}, run)
	err = call(work, run)
	if err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := run.ctx.Err(); err != nil {
		return err
	}
	manager.mu.Lock()
	current := manager.run == run
	manager.mu.Unlock()
	if !current {
		return context.Canceled
	}
	return nil
}

func (manager *telegramManager) cancelQR() {
	manager.mu.Lock()
	cancel, done := manager.qrCancel, manager.qrDone
	manager.qrCancel, manager.qrDone = nil, nil
	manager.mu.Unlock()
	if cancel != nil {
		cancel()
		<-done
	}
}

func (manager *telegramManager) stop() {
	manager.cancelQR()
	manager.mu.Lock()
	run := manager.run
	manager.run = nil
	manager.status.Connected = false
	manager.status.TokenURL, manager.status.Hint, manager.status.Error = "", "", ""
	manager.status.ExpiresAt = 0
	manager.phone, manager.codeHash = "", ""
	if manager.status.User == nil {
		manager.status.State = "unconfigured"
		if manager.status.Configured {
			manager.status.State = "logged_out"
		}
	}
	manager.mu.Unlock()
	if run != nil {
		run.cancel()
		<-run.done
	}
}

func (manager *telegramManager) suspendConnections() func() {
	manager.mu.Lock()
	manager.maintaining = true
	manager.mu.Unlock()
	return func() { manager.mu.Lock(); manager.maintaining = false; manager.mu.Unlock() }
}

func (manager *telegramManager) resetNetwork() {
	manager.mu.Lock()
	if manager.run != nil {
		manager.run.cancel()
	}
	manager.mu.Unlock()
	manager.operationMu.Lock()
	defer manager.operationMu.Unlock()
	manager.mu.Lock()
	active := manager.run != nil
	manager.mu.Unlock()
	resume := manager.suspendConnections()
	defer resume()
	manager.stop()
	if active {
		manager.mu.Lock()
		if manager.status.Configured {
			manager.startLocked()
		}
		manager.mu.Unlock()
	}
}

func (manager *telegramManager) saveCredentials(input nativeInput) (telegramAuthStatus, error) {
	credentials := telegramCredentials{APIID: input.APIID, APIHash: strings.ToLower(strings.TrimSpace(input.APIHash))}
	if !input.Clear {
		if err := credentials.validate(); err != nil {
			return manager.snapshot(), err
		}
	}
	manager.operationMu.Lock()
	defer manager.operationMu.Unlock()
	manager.mu.Lock()
	unchanged := manager.credentials == credentials && !input.Clear
	manager.mu.Unlock()
	if unchanged {
		return manager.snapshot(), nil
	}
	resume := manager.suspendConnections()
	defer resume()
	manager.stop()
	manager.mu.Lock()
	manager.status.User = nil
	manager.status.State = "unconfigured"
	if manager.status.Configured {
		manager.status.State = "logged_out"
	}
	clear(manager.channels)
	clear(manager.users)
	clear(manager.details)
	manager.mu.Unlock()
	if err := manager.media.clear(); err != nil {
		return manager.snapshot(), err
	}
	if err := manager.storage.clear(); err != nil {
		return manager.snapshot(), err
	}
	file := filepath.Join(manager.directory, "credentials.json")
	if input.Clear {
		if err := os.Remove(file); err != nil && !os.IsNotExist(err) {
			return manager.snapshot(), err
		}
		credentials = telegramCredentials{}
	} else {
		data, err := json.Marshal(credentials)
		if err != nil {
			return manager.snapshot(), err
		}
		if err := telegramPrivateWrite(file, data); err != nil {
			return manager.snapshot(), err
		}
	}
	manager.mu.Lock()
	manager.credentials = credentials
	manager.status = telegramAuthStatus{State: "unconfigured", Configured: !input.Clear}
	if !input.Clear {
		manager.status.State = "logged_out"
	}
	clear(manager.channels)
	clear(manager.users)
	clear(manager.details)
	manager.mu.Unlock()
	return manager.snapshot(), nil
}

func (manager *telegramManager) statusResult(ctx context.Context) telegramAuthStatus {
	manager.mu.Lock()
	if manager.run != nil {
		select {
		case <-manager.run.done:
			manager.run.cancel()
			manager.run = nil
		default:
		}
	}
	if manager.status.Configured && manager.run == nil && !manager.maintaining {
		manager.startLocked()
	}
	run := manager.run
	user := manager.status.User
	var photo *tg.User
	if user != nil {
		photo = manager.users[user.ID]
	}
	manager.mu.Unlock()
	if photo != nil {
		avatar, err := manager.userAvatar(ctx, photo)
		if err == nil {
			manager.mu.Lock()
			if manager.run == run && manager.status.User != nil && manager.status.User.ID == photo.ID {
				manager.status.User.AvatarURL = avatar
			}
			manager.mu.Unlock()
		}
	}
	return manager.snapshot()
}

func (manager *telegramManager) passwordNeeded(ctx context.Context, run *telegramRun, err error) error {
	if !tgerr.Is(err, "SESSION_PASSWORD_NEEDED") && !errors.Is(err, auth.ErrPasswordAuthNeeded) {
		return err
	}
	password, getErr := run.api.AccountGetPassword(ctx)
	if getErr != nil {
		return getErr
	}
	manager.mu.Lock()
	if manager.run == run {
		manager.status.State, manager.status.Hint, manager.status.Error = "password_required", password.Hint, ""
		manager.status.TokenURL = ""
		manager.status.ExpiresAt = 0
	}
	manager.mu.Unlock()
	return nil
}

func (manager *telegramManager) finishAuth(run *telegramRun, authorization *tg.AuthAuthorization) error {
	user, ok := authorization.User.(*tg.User)
	if !ok {
		return fmt.Errorf("Telegram 返回无效用户类型 %T", authorization.User)
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.run != run || run.ctx.Err() != nil {
		return context.Canceled
	}
	manager.setUserLocked(user)
	return nil
}

func (manager *telegramManager) startQR(ctx context.Context) (telegramAuthStatus, error) {
	manager.operationMu.Lock()
	defer manager.operationMu.Unlock()
	manager.cancelQR()
	run, err := manager.ensure(ctx)
	if err != nil {
		return manager.snapshot(), err
	}
	if manager.snapshot().State == "authorized" {
		return manager.snapshot(), nil
	}
	qrctx, cancel := context.WithCancel(run.ctx)
	done := make(chan struct{})
	shown := make(chan struct{})
	var once sync.Once
	manager.mu.Lock()
	manager.qrCancel, manager.qrDone = cancel, done
	manager.status.State, manager.status.Error = "connecting", ""
	manager.phone, manager.codeHash = "", ""
	manager.mu.Unlock()
	go func() {
		defer close(done)
		defer once.Do(func() { close(shown) })
		authorization, err := run.qr.Auth(qrctx, run.loggedIn, func(ctx context.Context, token qrlogin.Token) error {
			manager.mu.Lock()
			if manager.run == run && qrctx.Err() == nil {
				manager.status.State, manager.status.TokenURL, manager.status.ExpiresAt = "qr_waiting", token.URL(), token.Expires().UnixMilli()
			}
			manager.mu.Unlock()
			once.Do(func() { close(shown) })
			return ctx.Err()
		})
		if qrctx.Err() != nil {
			return
		}
		if err != nil {
			err = manager.passwordNeeded(qrctx, run, err)
		} else {
			err = manager.finishAuth(run, authorization)
		}
		if err != nil {
			manager.mu.Lock()
			if manager.run == run {
				manager.status.State, manager.status.Error = "error", err.Error()
			}
			manager.mu.Unlock()
		}
	}()
	select {
	case <-ctx.Done():
		cancel()
		<-done
		return manager.snapshot(), ctx.Err()
	case <-shown:
		return manager.snapshot(), nil
	}
}

func (manager *telegramManager) authAction(ctx context.Context, input nativeInput) (telegramAuthStatus, error) {
	if input.Action == "tgAuthCancel" {
		manager.mu.Lock()
		if manager.run != nil {
			manager.run.cancel()
		}
		manager.mu.Unlock()
		manager.operationMu.Lock()
		defer manager.operationMu.Unlock()
		resume := manager.suspendConnections()
		defer resume()
		manager.stop()
		return manager.snapshot(), nil
	}
	manager.operationMu.Lock()
	defer manager.operationMu.Unlock()
	if input.Action == "tgAuthSendCode" {
		if !telegramPhonePattern.MatchString(input.Phone) {
			return manager.snapshot(), errors.New("请输入国际格式手机号，例如 +8613800000000")
		}
		manager.cancelQR()
	}
	err := manager.withAPI(ctx, false, func(ctx context.Context, run *telegramRun) error {
		switch input.Action {
		case "tgAuthSendCode":
			sent, err := run.auth.SendCode(ctx, input.Phone, auth.SendCodeOptions{})
			if err != nil {
				return err
			}
			switch value := sent.(type) {
			case *tg.AuthSentCode:
				manager.mu.Lock()
				manager.phone, manager.codeHash = input.Phone, value.PhoneCodeHash
				manager.status.State, manager.status.Error = "code_sent", ""
				manager.status.Hint = ""
				manager.mu.Unlock()
				return nil
			case *tg.AuthSentCodeSuccess:
				authorization, ok := value.Authorization.(*tg.AuthAuthorization)
				if !ok {
					return errors.New("此 Telegram 账号尚未完成注册")
				}
				return manager.finishAuth(run, authorization)
			default:
				return fmt.Errorf("Telegram 返回不支持的验证码流程 %T", sent)
			}
		case "tgAuthVerifyCode":
			manager.mu.Lock()
			phone, hash, state := manager.phone, manager.codeHash, manager.status.State
			manager.mu.Unlock()
			if state != "code_sent" || input.Code == "" {
				return errors.New("请先发送验证码并填写收到的验证码")
			}
			authorization, err := run.auth.SignIn(ctx, phone, input.Code, hash)
			if err != nil {
				return manager.passwordNeeded(ctx, run, err)
			}
			return manager.finishAuth(run, authorization)
		case "tgAuthVerifyPassword":
			if manager.snapshot().State != "password_required" || input.Password == "" {
				return errors.New("当前无需两步验证密码，或密码为空")
			}
			authorization, err := run.auth.Password(ctx, input.Password)
			if err != nil {
				return err
			}
			return manager.finishAuth(run, authorization)
		}
		return errors.New("Telegram 授权操作无效")
	})
	if err != nil {
		manager.mu.Lock()
		manager.status.Error = err.Error()
		manager.mu.Unlock()
	}
	return manager.snapshot(), err
}

func (manager *telegramManager) logout(ctx context.Context) (telegramAuthStatus, error) {
	manager.operationMu.Lock()
	defer manager.operationMu.Unlock()
	manager.cancelQR()
	err := manager.withAPI(ctx, false, func(ctx context.Context, run *telegramRun) error { _, err := run.api.AuthLogOut(ctx); return err })
	resume := manager.suspendConnections()
	defer resume()
	manager.stop()
	storageErr := manager.storage.clear()
	cacheErr := manager.media.clear()
	manager.mu.Lock()
	manager.status = telegramAuthStatus{State: "logged_out", Configured: manager.credentials.APIID != 0}
	if !manager.status.Configured {
		manager.status.State = "unconfigured"
	}
	clear(manager.channels)
	clear(manager.users)
	clear(manager.details)
	manager.mu.Unlock()
	if storageErr != nil || cacheErr != nil {
		return manager.snapshot(), errors.Join(err, storageErr, cacheErr)
	}
	return manager.snapshot(), nil
}

func (manager *telegramManager) testConnection(ctx context.Context) (any, error) {
	start := time.Now()
	if !manager.snapshot().Configured {
		connection, err := dcs.Plain(dcs.PlainOptions{Dial: telegramDial(manager.engine.downloader.proxyRouter)}).Primary(ctx, 2, dcs.Prod())
		if err != nil {
			return nil, err
		}
		if err := connection.Close(); err != nil {
			return nil, err
		}
		return map[string]any{"connected": true, "transport": "tcp", "latencyMs": time.Since(start).Milliseconds()}, nil
	}
	err := manager.withAPI(ctx, false, func(ctx context.Context, run *telegramRun) error { _, err := run.api.HelpGetNearestDC(ctx); return err })
	if err != nil {
		return nil, err
	}
	return map[string]any{"connected": true, "latencyMs": time.Since(start).Milliseconds()}, nil
}
