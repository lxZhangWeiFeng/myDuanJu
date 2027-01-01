package core

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
)

const maxCategoryDepth = 3

var categoryFilterKey = regexp.MustCompile(`^[A-Za-z0-9_-]{1,32}$`)

type CategoryFilterOption struct {
	Value string `json:"value"`
	Name  string `json:"name"`
}

type CategoryFilter struct {
	Key     string                 `json:"key"`
	Name    string                 `json:"name"`
	Options []CategoryFilterOption `json:"options"`
}

type CategoryChild = Category

type Category struct {
	ID         string           `json:"id"`
	Name       string           `json:"name"`
	Group      string           `json:"group,omitempty"`
	Layout     string           `json:"layout,omitempty"`
	Selectable *bool            `json:"selectable,omitempty"`
	Children   []Category       `json:"children,omitempty"`
	Filters    []CategoryFilter `json:"filters,omitempty"`
}

type CategoryOptions struct {
	Items      []Category `json:"items"`
	Incomplete bool       `json:"incomplete,omitempty"`
	IncludeAll *bool      `json:"includeAll,omitempty"`
}

type CategoryOptionsProvider interface {
	CategoriesWithOptions(context.Context, bool) (CategoryOptions, error)
}

func cloneCategories(items []Category) []Category {
	cloned := slices.Clone(items)
	for i := range cloned {
		cloned[i].Children = cloneCategories(cloned[i].Children)
		if cloned[i].Selectable != nil {
			selectable := *cloned[i].Selectable
			cloned[i].Selectable = &selectable
		}
		cloned[i].Filters = slices.Clone(cloned[i].Filters)
		for index := range cloned[i].Filters {
			cloned[i].Filters[index].Options = slices.Clone(cloned[i].Filters[index].Options)
		}
	}
	return cloned
}

func validCategoryID(id string) bool {
	return id != "" && strings.TrimSpace(id) == id && len(id) <= 128 && !strings.ContainsAny(id, "|/\\\x00\r\n")
}

func normalizeCategoryChildren(categories []Category) []Category {
	var prune func([]Category, int) []Category
	prune = func(items []Category, depth int) []Category {
		if depth > maxCategoryDepth {
			return nil
		}
		var result []Category
		for index, item := range items {
			if (!(depth == 1 && index == 0 && item.ID == "") && !validRemoteCategoryID(item.ID)) || strings.TrimSpace(item.Name) == "" {
				continue
			}
			item.Children = prune(item.Children, depth+1)
			if item.Selectable != nil && !*item.Selectable && len(item.Children) == 0 {
				continue
			}
			result = append(result, item)
		}
		return result
	}
	categories = prune(categories, 1)
	depths := map[string]int{}
	var reserve func([]Category, int)
	reserve = func(items []Category, depth int) {
		if depth > maxCategoryDepth {
			return
		}
		for _, item := range items {
			if previous, found := depths[item.ID]; found && previous <= depth {
				continue
			}
			depths[item.ID] = depth
			reserve(item.Children, depth+1)
		}
	}
	reserve(categories, 1)
	seen := map[string]bool{}
	var clean func([]Category, int) []Category
	clean = func(items []Category, depth int) []Category {
		if depth > maxCategoryDepth {
			return nil
		}
		var result []Category
		for _, item := range items {
			if strings.TrimSpace(item.Name) == "" || depths[item.ID] != depth || seen[item.ID] {
				continue
			}
			seen[item.ID] = true
			item.Name, item.Group = strings.TrimSpace(item.Name), strings.TrimSpace(item.Group)
			item.Layout = normalizeCatalogLayout(item.Layout)
			item.Children = clean(item.Children, depth+1)
			item.Filters = normalizeCategoryFilters(item.Filters)
			if item.Selectable != nil && !*item.Selectable && len(item.Children) == 0 {
				continue
			}
			result = append(result, item)
		}
		return result
	}
	return clean(categories, 1)
}

func validRemoteCategoryID(id string) bool {
	return validCategoryID(id) && !strings.HasPrefix(id, "app:") && !strings.HasPrefix(id, "local:")
}

func normalizeCategoryFilters(filters []CategoryFilter) []CategoryFilter {
	var result []CategoryFilter
	keys := map[string]bool{}
	for _, filter := range filters {
		filter.Name = strings.TrimSpace(filter.Name)
		if !categoryFilterKey.MatchString(filter.Key) || keys[filter.Key] || filter.Name == "" {
			continue
		}
		values := map[string]bool{}
		var options []CategoryFilterOption
		for _, option := range filter.Options {
			option.Name = strings.TrimSpace(option.Name)
			if values[option.Value] || option.Name == "" || !validCatalogFilterValue(option.Value) {
				continue
			}
			values[option.Value] = true
			options = append(options, option)
			if len(options) == 64 {
				break
			}
		}
		if len(options) == 0 {
			continue
		}
		keys[filter.Key] = true
		filter.Options = options
		result = append(result, filter)
		if len(result) == 8 {
			break
		}
	}
	return result
}

func groupFlatCategories(items []Category) ([]Category, bool) {
	groups := map[string]int{}
	ids := map[string]bool{}
	for _, item := range items {
		if len(item.Children) > 0 {
			return items, false
		}
		if item.ID != "" && item.Group == "" {
			return items, false
		}
		ids[item.ID] = true
		if item.ID != "" && item.Group != "" {
			groups[item.Group] = 0
		}
	}
	if len(groups) < 2 {
		return items, false
	}
	clear(groups)
	var result []Category
	next := 0
	for _, item := range items {
		if item.ID == "" || item.Group == "" {
			result = append(result, item)
			continue
		}
		index, found := groups[item.Group]
		if !found {
			var id string
			for {
				id = fmt.Sprintf("group:%d", next)
				next++
				if !ids[id] {
					break
				}
			}
			selectable := false
			index = len(result)
			groups[item.Group] = index
			result = append(result, Category{ID: id, Name: item.Group, Selectable: &selectable})
		}
		result[index].Children = append(result[index].Children, item)
	}
	return result, true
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
	if !validRemoteCategoryID(category) {
		return false
	}
	if descriptor, ok := registeredDescriptor(source); ok {
		return descriptor.ValidCategory != nil && descriptor.ValidCategory(category)
	}
	return false
}

func (engine *nativeEngine) nativeCategories(ctx context.Context, source string, force bool) ([]Category, error) {
	options, err := engine.nativeCategoryOptions(ctx, source, force)
	return options.Items, err
}

func hasContentCategories(items []Category) bool {
	return slices.ContainsFunc(items, func(item Category) bool {
		return item.ID != "" || item.Layout != "" || len(item.Filters) > 0 || len(item.Children) > 0
	})
}

func (engine *nativeEngine) nativeCategoryOptions(ctx context.Context, source string, force bool) (CategoryOptions, error) {
	source = canonicalProviderSource(source)
	p, ok := engine.downloader.provider(source)
	if !ok {
		return CategoryOptions{}, errors.New("请选择有效站源")
	}
	version := providerModuleVersion(p)
	engine.mu.Lock()
	cached := cloneCategories(engine.categoryOptions[source])
	current := engine.categoryVersions[source] == version
	engine.mu.Unlock()
	if hasContentCategories(cached) && current && !force {
		includeAll := slices.ContainsFunc(cached, func(item Category) bool { return item.ID == "" })
		return CategoryOptions{Items: cached, IncludeAll: &includeAll}, nil
	}
	ctx = engine.withCatalogEpoch(ctx)
	var options CategoryOptions
	var err error
	if provider, ok := p.(CategoryOptionsProvider); ok {
		options, err = provider.CategoriesWithOptions(ctx, force)
	} else {
		options.Items, err = p.Categories(ctx, force)
	}
	items := slices.Clone(options.Items)
	if index := slices.IndexFunc(items, func(item Category) bool { return item.ID == "" }); index >= 0 {
		root := items[index]
		if strings.TrimSpace(root.Name) == "" {
			root.Name = "全部"
		}
		items = append([]Category{root}, slices.Delete(items, index, index+1)...)
	}
	all, grouped := groupFlatCategories(normalizeCategoryChildren(items))

	includeAll := !grouped || slices.ContainsFunc(all, func(item Category) bool { return item.ID == "" })
	if options.IncludeAll != nil {
		includeAll = *options.IncludeAll
	}
	if includeAll && (len(all) == 0 || all[0].ID != "") {
		all = append([]Category{{Name: "全部"}}, all...)
	}
	if !includeAll {
		all = slices.DeleteFunc(all, func(item Category) bool { return item.ID == "" })
	}
	options.Items, options.IncludeAll = all, &includeAll
	if errors.Is(err, ErrCategoriesIncomplete) {
		return options, nil
	}
	if err != nil {
		return CategoryOptions{}, err
	}
	if !hasContentCategories(all) {
		return CategoryOptions{}, errors.New("站源暂未返回内容分类，请稍后重试")
	}
	engine.rememberCategories(ctx, source, version, all)
	return options, nil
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
