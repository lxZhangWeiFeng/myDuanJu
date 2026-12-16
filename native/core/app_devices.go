package core

import "context"

func (engine *nativeEngine) sourceDevices(ctx context.Context, source string, register bool) (map[string]any, error) {
	if !nativeSourceAvailable(source) {
		return map[string]any{"ready": true}, nil
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return map[string]any{"ready": true}, nil
	}
	devices, ok := providerAs[DeviceProvider](p)
	if !ok {
		return map[string]any{"ready": true}, nil
	}
	if register {
		ctx = engine.withCatalogEpoch(ctx)
	}
	ready, err := devices.Devices(ctx, register)
	if err != nil {
		return nil, err
	}
	if register {
		engine.mu.Lock()
		scope := engine.downloader.cacheScope(ctx, source)
		if scope != nativeCacheSkip && engine.catalogSaveAllowedLocked(ctx) {
			engine.commitProviderStateLocked(source)
			if scope == nativeCacheMemory {
				engine.markIncognitoSourceLocked(source)
				engine.mu.Unlock()
				return map[string]any{"ready": ready}, nil
			}
		}
		engine.mu.Unlock()
		if scope == nativeCacheDisk {
			if err := engine.writeCatalogDisk(ctx); err != nil {
				return nil, err
			}
		}
	}
	return map[string]any{"ready": ready}, nil
}

func (engine *nativeEngine) sourceAccount(ctx context.Context, source, command string, payload []byte) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	account, ok := providerAs[AccountProvider](p)
	if !ok {
		return nil, errNativeBuildSource
	}
	result, err := account.Account(ctx, command, payload)
	if err == nil && command != "" && command != "status" && command != "captcha" {
		engine.clearDramaCaches(canonicalProviderSource(source))
	}
	return result, err
}
