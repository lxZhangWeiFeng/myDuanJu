package core

import (
	"context"
	"errors"
	"slices"
	"strings"
)

type CategoryChild struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

type Category struct {
	ID       string          `json:"id"`
	Name     string          `json:"name"`
	Children []CategoryChild `json:"children,omitempty"`
}

func cloneCategories(items []Category) []Category {
	cloned := slices.Clone(items)
	for i := range cloned {
		cloned[i].Children = slices.Clone(cloned[i].Children)
	}
	return cloned
}

func validCategoryID(id string) bool {
	return id != "" && strings.TrimSpace(id) == id && len(id) <= 128 && !strings.ContainsAny(id, "|/\\\x00\r\n")
}

func normalizeCategoryChildren(categories []Category) []Category {
	validRemoteID := func(id string) bool {
		return validCategoryID(id) && !strings.HasPrefix(id, "app:") && !strings.HasPrefix(id, "local:")
	}
	ids := make(map[string]bool, len(categories))
	for _, parent := range categories {
		if validRemoteID(parent.ID) {
			ids[parent.ID] = true
		}
	}
	parents := make(map[string]bool, len(categories))
	normalized := make([]Category, 0, len(categories))
	for i, parent := range categories {
		if !(i == 0 && parent.ID == "") && (!validRemoteID(parent.ID) || parents[parent.ID]) {
			continue
		}
		parents[parent.ID] = true
		var children []CategoryChild
		for _, child := range parent.Children {
			child.Name = strings.TrimSpace(child.Name)
			if child.Name == "" || !validRemoteID(child.ID) || ids[child.ID] {
				continue
			}
			ids[child.ID] = true
			children = append(children, child)
		}
		parent.Children = children
		normalized = append(normalized, parent)
	}
	return normalized
}

func nativeCatalogKey(source, category string) string {
	source = canonicalProviderSource(source)
	if category = strings.TrimSpace(category); category != "" {
		return source + "|" + category
	}
	return source
}

func ValidNativeCategory(source, category string) bool {
	if category == "" {
		return true
	}
	if !validCategoryID(category) {
		return false
	}
	if descriptor, ok := registeredDescriptor(source); ok {
		return descriptor.ValidCategory != nil && descriptor.ValidCategory(category)
	}
	return false
}

func (engine *nativeEngine) nativeCategories(ctx context.Context, source string, force bool) ([]Category, error) {
	source = canonicalProviderSource(source)
	all := []Category{{Name: "全部"}}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	version := providerModuleVersion(p)
	engine.mu.Lock()
	cached := cloneCategories(engine.categoryOptions[source])
	current := engine.categoryVersions[source] == version
	engine.mu.Unlock()
	if len(cached) > 1 && current && !force {
		return cached, nil
	}
	ctx = engine.withCatalogEpoch(ctx)
	categories, err := p.Categories(ctx, force)
	all = append(all, categories...)
	all = normalizeCategoryChildren(all)
	if errors.Is(err, ErrCategoriesIncomplete) {
		return all, nil
	}
	if err != nil {
		return nil, err
	}
	if len(all) == 1 {
		return nil, errors.New("站源暂未返回内容分类，请稍后重试")
	}
	engine.rememberCategories(ctx, source, version, all)
	return all, nil
}

func (engine *nativeEngine) rememberCategories(ctx context.Context, source, version string, all []Category) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	scope := engine.downloader.cacheScope(ctx, source)
	if scope == nativeCacheSkip || !engine.catalogSaveAllowedLocked(ctx) {
		return
	}
	if engine.categoryOptions == nil {
		engine.categoryOptions = map[string][]Category{}
	}
	if engine.categoryVersions == nil {
		engine.categoryVersions = map[string]string{}
	}
	engine.categoryOptions[source] = cloneCategories(all)
	engine.categoryVersions[source] = version
	if scope == nativeCacheMemory {
		engine.markIncognitoSourceLocked(source)
		return
	}
	engine.scheduleCatalogFlushLocked(source)
}

func providerModuleVersion(p Provider) string {
	if module, ok := p.(*jsProvider); ok {
		return module.module.manifest.Version
	}
	return ""
}
