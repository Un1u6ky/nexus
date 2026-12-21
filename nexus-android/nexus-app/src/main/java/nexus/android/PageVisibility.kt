package nexus.android

internal enum class Section(val label: String, val area: String, val features: List<WindowFeature> = emptyList()) {
    Devices("Devices", "Confirm devices"),
    Share("Share", "File transfer", listOf(WindowFeature.Files, WindowFeature.Clipboard, WindowFeature.Links)),
    Media("Media", "Remote camera", listOf(WindowFeature.Camera, WindowFeature.Microphone, WindowFeature.Sound, WindowFeature.Display)),
    Remote("Remote", "Device control", listOf(WindowFeature.Controls, WindowFeature.Trackpad));

    companion object {
        fun of(area: String): Section = when (area) {
            "File transfer", "Clipboard sync", "Activity handoff" -> Share
            "Remote camera", "Remote audio", "Sound", "Virtual display", "Remote desktop" -> Media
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

    fun allows(area: String): Boolean = when (TabletSection.of(area)) {
        TabletSection.Screen, TabletSection.Phone -> allowsTabletPage(area)
        else -> when (val section = Section.of(area)) {
            Section.Share -> sharePages.any { it.shareArea == area }
            else -> shows(section)
        }
    }

    fun tabletEnabled(section: TabletSection) = "tabletSection.${section.name}" !in hidden
    fun tabletEnabled(page: String) = "tabletPage.$page" !in hidden
    private fun allowsTabletPage(page: String) = tabletEnabled(TabletSection.of(page)) && tabletEnabled(page)
    fun withTabletSection(section: TabletSection, enabled: Boolean): PageVisibility {
        val next = withItem("tabletSection.${section.name}", enabled)
        return if (enabled && section.pages.none(next::tabletEnabled)) section.pages.fold(next) { current, page -> current.withTabletPage(page, true) } else next
    }
    fun withTabletPage(page: String, enabled: Boolean) = withItem("tabletPage.$page", enabled)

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

/** A broad window gets the tablet workspace, including an unfolded book-style phone. */
internal fun tabletWindow(widthDp: Int, heightDp: Int, foldable: Boolean): Boolean =
    widthDp >= (if (foldable) 480 else 600) && heightDp >= 480

/** Widths of the tablet sidebar and its device master-detail workspace, in dp. */
internal fun tabletSidebarWidth(windowWidth: Int, collapsed: Boolean): Int = when {
    collapsed -> 64
    windowWidth < 700 -> 176
    else -> 200
}

internal fun tabletSplitDevices(workspaceWidth: Int, landscape: Boolean): Boolean = landscape && workspaceWidth >= 560

internal fun tabletDeviceListWidth(workspaceWidth: Int): Int = (workspaceWidth * 0.37).toInt().coerceIn(240, 340)

internal enum class TabletSection(val label: String, val pages: List<String>) {
    Devices("Devices", listOf("Confirm devices")),
    Share("Share", listOf("File transfer", "Clipboard sync", "Activity handoff")),
    Screen("Screen", listOf("Remote desktop", "Virtual display")),
    Phone("Phone", listOf("Notifications", "Calls", "Phone data")),
    Media("Media", listOf("Sound", "Remote camera", "Remote audio")),
    Remote("Remote", listOf("Device control"));

    fun visiblePages(visibility: PageVisibility): List<String> = pages.filter { page ->
        when (page) {
            "Remote desktop", "Virtual display", "Notifications", "Calls", "Phone data" -> visibility.allows(page)
            "Sound" -> visibility.shows(WindowFeature.Sound)
            "Remote camera" -> visibility.shows(WindowFeature.Camera)
            "Remote audio" -> visibility.shows(WindowFeature.Microphone)
            else -> visibility.allows(page)
        }
    }

    companion object {
        fun of(area: String) = entries.firstOrNull { area in it.pages } ?: Devices
        fun compactArea(area: String) = when (of(area)) {
            Screen -> "Remote camera"
            Phone -> "Confirm devices"
            Media -> if (area == "Sound") "Remote camera" else area
            else -> area
        }
    }
}
