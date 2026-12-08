package nexus.android

internal enum class Section(val label: String, val area: String, val features: List<WindowFeature> = emptyList()) {
    Devices("Devices", "Confirm devices"),
    Share("Share", "File transfer", listOf(WindowFeature.Files, WindowFeature.Clipboard, WindowFeature.Links)),
    Media("Media", "Remote camera", listOf(WindowFeature.Camera, WindowFeature.Microphone, WindowFeature.Sound, WindowFeature.Display)),
    Remote("Remote", "Device control", listOf(WindowFeature.Controls, WindowFeature.Trackpad));

    companion object {
        fun of(area: String): Section = when (area) {
            "File transfer", "Clipboard sync", "Activity handoff" -> Share
            "Remote camera", "Remote audio" -> Media
            "Device control" -> Remote
            else -> Devices
        }
    }
}

internal enum class WindowFeature(val label: String, val shareArea: String? = null) {
    Files("Files", "File transfer"),
    Clipboard("Clipboard", "Clipboard sync"),
    Links("Links", "Activity handoff"),
    Camera("Camera"),
    Microphone("Microphone"),
    Sound("Sound"),
    Display("Virtual display"),
    Controls("Computer controls"),
    Trackpad("Trackpad"),
}

/** Store hidden items so features added in later versions appear by default. */
internal data class PageVisibility(val hidden: Set<String> = emptySet()) {
    fun enabled(section: Section) = section == Section.Devices || "section.${section.name}" !in hidden

    fun enabled(feature: WindowFeature) = "feature.${feature.name}" !in hidden

    fun shows(section: Section) = section == Section.Devices || enabled(section) && section.features.any(::enabled)

    fun shows(feature: WindowFeature) = enabled(feature) && Section.entries.any { enabled(it) && feature in it.features }

    val sharePages: List<WindowFeature>
        get() = Section.Share.features.filter(::shows)

    fun entry(section: Section): String? = when {
        !shows(section) -> null
        section == Section.Share -> sharePages.first().shareArea
        else -> section.area
    }

    fun allows(area: String): Boolean = when (val section = Section.of(area)) {
        Section.Share -> sharePages.any { it.shareArea == area }
        else -> shows(section)
    }

    fun withSection(section: Section, enabled: Boolean): PageVisibility {
        if (section == Section.Devices) return this
        val updated = withItem("section.${section.name}", enabled)
        return if (enabled && !updated.shows(section)) {
            section.features.fold(updated) { visibility, feature -> visibility.withFeature(feature, true) }
        } else updated
    }

    fun withFeature(feature: WindowFeature, enabled: Boolean) = withItem("feature.${feature.name}", enabled)

    private fun withItem(key: String, enabled: Boolean) =
        PageVisibility(if (enabled) hidden - key else hidden + key)
}
