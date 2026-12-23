package core

import "errors"

var errNativeBuildSource = errors.New("当前版本不包含此站源")

func nativeSourceAvailable(source string) bool {
	return nativeSourceError(source) == nil
}

func nativeSourceError(source string) error {
	descriptor, ok := registeredDescriptor(canonicalProviderSource(source))
	if !ok {
		return errNativeBuildSource
	}
	if descriptor.loadError != nil {
		if err := descriptor.loadError(); err != nil {
			if errors.Is(err, errPythonMissing) {
				return errPythonMissing
			}
			return errModuleLoad
		}
	}
	return nil
}

func nativeDramaAvailable(drama LibraryDrama) bool {
	return nativeDramaSourceError(drama) == nil
}

func nativeDramaSourceError(drama LibraryDrama) error {
	source, _, valid := SplitProviderDramaID(drama.ID)
	if !valid || (drama.Source != "" && canonicalProviderSource(drama.Source) != source) {
		return errNativeBuildSource
	}
	return nativeSourceError(source)
}

func nativeChapterAvailable(drama LibraryDrama, chapter Chapter) bool {
	if !nativeDramaAvailable(drama) {
		return false
	}
	return nativeChapterMatches(drama, chapter)
}

func nativeChapterMatches(drama LibraryDrama, chapter Chapter) bool {
	source, _, _ := SplitProviderDramaID(drama.ID)
	if chapter.Source != "" && canonicalProviderSource(chapter.Source) != source {
		return false
	}
	if chapterSource, _, valid := SplitProviderDramaID(chapter.ID); valid && chapterSource != source {
		return false
	}
	return true
}

func (descriptor SourceDescriptor) offlineOnly() bool {
	return descriptor.python && descriptor.loadError != nil && errors.Is(descriptor.loadError(), errPythonMissing)
}

func nativeOfflineDrama(drama LibraryDrama) bool {
	source, _, valid := SplitProviderDramaID(drama.ID)
	if !valid || drama.Source != "" && canonicalProviderSource(drama.Source) != source {
		return false
	}
	descriptor, ok := registeredDescriptor(source)
	return ok && descriptor.offlineOnly()
}

func nativeDownloadAvailable(job nativeDownloadJob) bool {
	return nativeChapterAvailable(job.Drama, job.Chapter) || job.State == "completed" &&
		nativeOfflineDrama(job.Drama) && nativeChapterMatches(job.Drama, job.Chapter)
}

func nativeActionSource(input nativeInput) string {
	if input.Source != "" {
		return canonicalProviderSource(input.Source)
	}
	if input.Action == "soraniAccount" {
		return "sorani"
	}
	return ""
}

func nativeAuthorizeInput(input nativeInput) error {
	switch input.Action {
	case "recommendations", "cachedRecommendations", "suggestions", "soraniAccount", "sourceAccount", "catalog", "cached", "categories":
		return nativeSourceError(nativeActionSource(input))
	case "rankings":
		board, found := findRankingBoard(input.Board)
		if !found {
			return errNativeBuildSource
		}
		return nativeSourceError(board.Source)
	case "cast":
		if input.Command == "play" {
			if err := nativeDramaSourceError(input.Drama); err != nil {
				return err
			}
			if !nativeChapterAvailable(input.Drama, input.Chapter) {
				return errNativeBuildSource
			}
		}
	case "cover", "prepareCover", "detail", "seasons", "metadata", "followCheck", "followSeasons", "resolve", "preload", "enqueueDownloads", "localPlayback":
		if err := nativeDramaSourceError(input.Drama); err != nil {
			local := input.Action == "localPlayback" || (input.Action == "resolve" || input.Action == "preload") && !input.Force
			if local && nativeOfflineDrama(input.Drama) && nativeChapterMatches(input.Drama, input.Chapter) {
				return nil
			}
			return err
		}
		if (input.Action == "resolve" || input.Action == "preload") && !nativeChapterAvailable(input.Drama, input.Chapter) {
			return errNativeBuildSource
		}
	}
	return nil
}
