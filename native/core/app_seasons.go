package core

import (
	"context"
	"errors"
)

type nativeSeason struct {
	Number int          `json:"number"`
	Drama  LibraryDrama `json:"drama"`
}

func (engine *nativeEngine) nativeSeasons(ctx context.Context, drama LibraryDrama, refresh ...bool) (any, error) {
	source, sourceID, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	force := len(refresh) > 0 && refresh[0]
	scope := engine.downloader.cacheScope(ctx, source)
	key := nativeResponseKey{nativeResponseScope: nativeResponseScope{source: source, scope: scope},
		sourceID: sourceID, revision: engine.downloader.providerRevision(source)}
	items, err := engine.seasonResponses().getOrFetch(ctx, key, force, scope != nativeCacheSkip, func(work context.Context) ([]nativeSeason, error) {
		provider, ok := providerAs[SeasonProvider](p)
		if !ok {
			return []nativeSeason{}, nil
		}
		seasons, err := provider.Seasons(work, sourceID)
		if err != nil {
			return nil, err
		}
		result := make([]nativeSeason, 0, len(seasons))
		current := false
		for _, season := range seasons {
			item := NativeNormalize(season.Drama)
			current = current || (item.Source == source && item.SourceID == sourceID)
			result = append(result, nativeSeason{Number: season.Number, Drama: item})
		}
		if !current || len(result) < 2 {
			return []nativeSeason{}, nil
		}
		return result, nil
	})
	if err != nil {
		return nil, err
	}
	if engine.downloader.cacheScope(ctx, source) != scope || engine.downloader.providerRevision(source) != key.revision {
		return nil, context.Canceled
	}
	for index := range items {
		item := &items[index].Drama
		if item.Source == source && item.SourceID == sourceID {
			item.ID = drama.ID
			*item = MergeNativeDrama(cloneLibraryDrama(drama), *item)
		}
	}
	return map[string]any{"items": items}, nil
}
