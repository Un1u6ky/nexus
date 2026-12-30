package nexus.android

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.outlined.ViewSidebar
import androidx.compose.material3.VerticalDivider
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.toAndroidDragEvent
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.material.icons.filled.Monitor
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.material3.Surface
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.DoNotDisturbOn
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Email
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Contacts
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Message
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Phone
import androidx.compose.material.icons.filled.Photo
import androidx.compose.material.icons.filled.SettingsRemote
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberTopAppBarState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.window.layout.WindowInfoTracker
import androidx.window.layout.FoldingFeature
import java.util.UUID
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import nexus.android.audio.AudioScreen
import nexus.android.calls.CallSharing
import nexus.android.camera.CameraScreen
import nexus.android.clipboard.ClipboardScreen
import nexus.android.appupdate.UpdateSection
import nexus.android.core.FeatureName
import nexus.android.core.L
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TrustedDevice
import nexus.android.device.DeviceScreen
import nexus.android.files.DeviceLines
import nexus.android.files.FileTransferScreen
import nexus.android.files.platformIcon
import nexus.android.files.presentationPlatform
import nexus.android.find.FindPage
import nexus.android.find.FindSoundButton
import nexus.android.device.BatteryBadge
import nexus.android.device.DevicePage
import nexus.android.device.thisPhoneItem
import nexus.android.files.BlockedScreen
import nexus.android.files.RecentTransfers
import nexus.android.files.LogLine
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.automirrored.filled.ListAlt
import nexus.android.ui.NavRow
import nexus.android.ui.Card
import nexus.android.ui.Empty
import nexus.android.find.findPlayingItem
import nexus.android.handoff.HandoffScreen
import nexus.android.notifications.InboxScreen
import nexus.android.notifications.NotificationRelay
import nexus.android.presence.PhonePresence
import nexus.android.display.DisplayCard
import nexus.android.display.DisplayFullScreen
import nexus.android.remote.RemoteScreen
import nexus.android.sound.ComputerSoundCard
import nexus.android.sound.PhoneSoundCard
import nexus.android.sound.PhoneSoundShare
import nexus.android.sound.SoundPeer
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle
import nexus.android.ui.ToggleRow

private val Section.icon: ImageVector
    get() = when (this) {
        Section.Devices -> Icons.Filled.VerifiedUser
        Section.Share -> Icons.Filled.SwapHoriz
        Section.Media -> Icons.Filled.Videocam
        Section.Remote -> Icons.Filled.SettingsRemote
    }

private data class DeviceAction(val area: String, val label: String, val icon: ImageVector)

/** Pages that open from Devices with a back arrow. The names stay English: they are keys. */
private val devicePages = setOf("Add device", "Device", "Device info", "Find device", "Blocked devices")

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NexusApp(model: AppModel) {
    model.direct?.let { nexus.android.direct.DirectConsent(it, model::approveDirect) }
    val context = LocalContext.current
    val wifiPermission = if (android.os.Build.VERSION.SDK_INT >= 33) android.Manifest.permission.NEARBY_WIFI_DEVICES
        else android.Manifest.permission.ACCESS_FINE_LOCATION
    val wifiRequest = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        model.directPermissionResult(it[wifiPermission] == true)
    }
    LaunchedEffect(model.pendingDirectPermission) {
        if (model.pendingDirectPermission != null) {
            if (context.checkSelfPermission(wifiPermission) == android.content.pm.PackageManager.PERMISSION_GRANTED)
                model.directPermissionResult(true)
            else if (android.os.Build.VERSION.SDK_INT >= 33) wifiRequest.launch(arrayOf(wifiPermission))
            else wifiRequest.launch(arrayOf(android.Manifest.permission.ACCESS_COARSE_LOCATION, wifiPermission))
        }
    }
    var soundRecipient by rememberSaveable { mutableStateOf<String?>(null) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments(), model::sendPicked)
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(), model::sendPicked)
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) model.chooseSaveFolder(uri)
    }
    val consent = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val data = result.data
        val id = soundRecipient?.let(UUID::fromString)
        soundRecipient = null
        if (result.resultCode == Activity.RESULT_OK && data != null) model.hub.startPhoneSound(result.resultCode, data, id)
    }
    val startSound = {
        soundRecipient = model.mediaDevice?.toString()
        consent.launch(PhoneSoundShare.consent(context))
    }
    val config = LocalConfiguration.current
    val activity = context as? Activity
    val folds = remember(activity) { activity?.let { WindowInfoTracker.getOrCreate(it).windowLayoutInfo(it) } }
    val layout = folds?.collectAsState(initial = null)?.value
    val hinge = remember(context) { context.packageManager.hasSystemFeature("android.hardware.sensor.hinge_angle") }
    val foldable = hinge || layout?.displayFeatures?.any { it is FoldingFeature } == true
    val tablet = tabletWindow(config.screenWidthDp, config.screenHeightDp, foldable)
    val landscape = config.screenWidthDp > config.screenHeightDp
    LaunchedEffect(tablet) {
        if (tablet) model.enableTabletClient()
    }
    LaunchedEffect(tablet, model.area) {
        if (!tablet) {
            val area = TabletSection.compactArea(model.area)
            if (area != model.area) model.select(if (model.pageVisibility.allows(area)) area else "Confirm devices")
        }
    }
    val tab = Section.of(model.area)
    val tabletTab = TabletSection.of(model.area)
    val info = model.area in devicePages
    val back = { model.select("Confirm devices") }
    var inboxOpen by remember { mutableStateOf(false) }
    var recentOpen by remember { mutableStateOf(false) }
    BackHandler(enabled = info, onBack = back)
    NexusTheme {
        // The whole window draws again when the language changes in Settings.
        key(model.language) {
            // A computer's monitor fills the whole screen; the tabs come back when it ends.
            val peer = model.hub.trackpadPeer
            if (peer != null) {
                BackHandler { model.hub.closeTrackpad() }
                androidx.compose.runtime.DisposableEffect(peer) { onDispose { model.hub.closeTrackpad() } }
                androidx.compose.runtime.LaunchedEffect(model.hub.remotePeers()) {
                    if (model.hub.remotePeers().none { it.id == peer && it.trackpad }) model.hub.closeTrackpad()
                }
                nexus.android.input.TrackpadScreen(model.hub.trackpadReady, model.hub.trackpadSpaces, model.hub.trackpadZoom, model.hub.trackpadWindowSwitcher,
                    model.hub.trackpadError, model.hub::sendInput, { model.hub.openTrackpad(peer) }, model.hub::closeTrackpad)
            } else if (model.display.showing != null) {
                DisplayFullScreen(model.display)
            } else {
                val scroll = key(model.area) { TopAppBarDefaults.pinnedScrollBehavior(rememberTopAppBarState()) }
                Scaffold(
                    modifier = Modifier.nestedScroll(scroll.nestedScrollConnection),
                    topBar = {
                        // A compact bar with a big title: the tab content starts right under the status bar.
                        if (!tablet) TopAppBar(
                            // A page opened from Devices has a back arrow beside its title: a smaller title fits on one line.
                            title = {
                                Text(
                                    when {
                                        model.area == "Device" -> model.trusted.firstOrNull { it.id == model.openedDevice }?.name.orEmpty()
                                        info -> L.t(if (model.area == "Blocked devices") "Blocked" else model.area)
                                        else -> L.t(tab.label)
                                    },
                                    style = if (info) MaterialTheme.typography.titleLarge else MaterialTheme.typography.headlineMedium,
                                    maxLines = 1,
                                    overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                                )
                            },
                            navigationIcon = {
                                if (info) {
                                    IconButton(onClick = back) {
                                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = L.t("Back"))
                                    }
                                }
                            },
                            actions = {
                                // What computers sent collects behind the bell on every tab; a dot says something is new.
                                InboxButton(model.hub.unread() > 0) { inboxOpen = true }
                                IconButton(onClick = { model.settingsOpen = true }) {
                                    Icon(Icons.Outlined.Settings, contentDescription = L.t("Settings"))
                                }
                            },
                            scrollBehavior = scroll,
                        )
                    },
                    bottomBar = {
                        if (!tablet) NavigationBar {
                            Section.entries.filter(model.pageVisibility::shows).forEach { item ->
                                NavigationBarItem(
                                    selected = tab == item,
                                    onClick = { if (tab != item || info) model.pageVisibility.entry(item)?.let(model::select) },
                                    // The count of devices that wait sits on Devices › Add device, not on the tab.
                                    icon = { Icon(item.icon, contentDescription = null) },
                                    label = { Text(L.t(item.label), maxLines = 1) },
                                )
                            }
                        }
                    },
                ) { padding ->
                    Row(Modifier.padding(padding).fillMaxSize()) {
                        if (tablet) TabletSidebar(model, tabletTab)
                        Box(Modifier.weight(1f).fillMaxHeight()) {
                            Column(Modifier.fillMaxSize()) {
                                if (tablet) {
                                    TabletHeader(
                                        title = if (info && model.area != "Device") L.t(if (model.area == "Blocked devices") "Blocked" else model.area) else L.t(tabletTab.label),
                                        back = back.takeIf { info },
                                        unread = model.hub.unread() > 0,
                                        onInbox = { inboxOpen = true },
                                    )
                                }
                                Box(Modifier.weight(1f).fillMaxWidth()) {
                                    AnimatedContent(
                                        targetState = when {
                                            tab == Section.Share -> "Share"
                                            tablet && model.area == "Device" -> "Confirm devices"
                                            tablet && tabletTab != TabletSection.Devices && tabletTab != TabletSection.Remote -> tabletTab.label
                                            else -> model.area
                                        },
                                        transitionSpec = {
                                            when {
                                                targetState == "Device" && initialState != "Device" -> deviceOpenTransition()
                                                initialState == "Device" && targetState != "Device" -> deviceBackTransition()
                                                else -> fadeIn() togetherWith fadeOut()
                                            }
                                        },
                                        label = "tab",
                                    ) { shown ->
                                        when (shown) {
                                            "Share" -> SharePage(
                                                model, onSend = { picker.launch(arrayOf("*/*")) },
                                                onSendPhotos = { photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)) },
                                                onAllRecent = { recentOpen = true }, tablet = tablet,
                                            )
                                            "Confirm devices" -> if (tablet) TabletDevices(model, landscape) else DeviceList(model, tablet = false)
                                            "Device" -> model.openedDevice?.let { id -> DeviceArea(model, id, tablet = false) }
                                            "Add device" -> nexus.android.files.AddDeviceScreen(
                                                devices = model.nearby,
                                                trusting = model.trusting,
                                                onTrust = model::trust,
                                                onBlock = model::block,
                                            )
                                            "Find device" -> FindPage(model.findPeers, model::playFind, model::stopRemoteFind)
                                            "Blocked devices" -> BlockedScreen(model.trusted, model::removeTrust) { id -> model.deviceCard(id)?.platform }
                                            "Screen", "Phone", "Media" -> TabletWorkspace(model, TabletSection.entries.first { it.label == shown }, startSound)
                                            "Remote camera", "Remote audio", "Sound", "Virtual display", "Remote desktop" -> MediaPage(model, onPhoneSound = startSound)
                                            "Device control" -> RemotePage(model)
                                            "Device info" -> DeviceScreen(model.deviceName, model.localFacts, model.deviceCards)
                                            else -> Unit
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if (model.settingsOpen) {
                SettingsSheet(model, onChooseFolder = { folder.launch(model.downloadsLocation()) }, tablet = tablet)
            }
            if (inboxOpen) {
                InboxSheet(model) { inboxOpen = false }
            }
            if (recentOpen) {
                RecentSheet(model) { recentOpen = false }
            }
            Dialogs(model, onChooseFolder = { folder.launch(model.downloadsLocation()) })
        }
    }
}


private val TabletSection.icon: ImageVector
    get() = when (this) {
        TabletSection.Devices -> Icons.Filled.Devices
        TabletSection.Share -> Section.Share.icon
        TabletSection.Screen -> Icons.Filled.Monitor
        TabletSection.Phone -> Icons.Filled.PhoneAndroid
        TabletSection.Media -> Section.Media.icon
        TabletSection.Remote -> Section.Remote.icon
    }

private val TabletSection.customizationSection: Section?
    get() = when (this) {
        TabletSection.Share -> Section.Share
        TabletSection.Media -> Section.Media
        TabletSection.Remote -> Section.Remote
        else -> null
    }

@Composable
private fun InboxButton(unread: Boolean, onClick: () -> Unit) {
    IconButton(onClick = onClick) {
        if (unread) {
            BadgedBox(badge = { Badge() }) { Icon(Icons.Outlined.Notifications, L.t("Notifications")) }
        } else {
            Icon(Icons.Outlined.Notifications, L.t("Notifications"))
        }
    }
}

@Composable
private fun TabletHeader(title: String, back: (() -> Unit)?, unread: Boolean, onInbox: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 64.dp).padding(start = 16.dp, end = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (back != null) IconButton(onClick = back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, L.t("Back")) }
        Text(title, modifier = Modifier.weight(1f), style = MaterialTheme.typography.headlineLarge,
            fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        InboxButton(unread, onInbox)
    }
}

@Composable
private fun TabletSidebar(model: AppModel, current: TabletSection) {
    val width = LocalConfiguration.current.screenWidthDp
    var collapsed by rememberSaveable { mutableStateOf(width < 600) }
    val sidebarWidth by animateDpAsState(
        targetValue = tabletSidebarWidth(width, collapsed).dp,
        animationSpec = tween(durationMillis = 250),
        label = "sidebar width",
    )
    val selectedPages = remember { mutableMapOf<TabletSection, String>() }
    LaunchedEffect(model.area) { if (model.area in current.pages) selectedPages[current] = model.area }
    Surface(
        color = MaterialTheme.colorScheme.surfaceContainer,
        shape = MaterialTheme.shapes.extraLarge,
        modifier = Modifier.fillMaxHeight().padding(start = 8.dp, top = 8.dp, bottom = 8.dp)
            .width(sidebarWidth),
    ) {
        Column(Modifier.padding(6.dp)) {
            Box(Modifier.fillMaxWidth().height(54.dp).padding(bottom = 6.dp)) {
                SidebarLabel(!collapsed, Modifier.align(Alignment.CenterStart).padding(start = 10.dp, end = 48.dp)) {
                    Text("Nexus", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, maxLines = 1)
                }
                IconButton(onClick = { collapsed = !collapsed }, modifier = Modifier.align(Alignment.CenterEnd)) {
                    Icon(Icons.Outlined.ViewSidebar, L.t(if (collapsed) "Expand sidebar" else "Collapse sidebar"))
                }
            }
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                TabletSection.entries.forEach { section ->
                    val pages = section.visiblePages(model.pageVisibility)
                    if (pages.isNotEmpty()) {
                        TabletSidebarItem(section.label, section.icon, collapsed, current == section) {
                            model.select(selectedPages[section]?.takeIf { it in pages } ?: pages.first())
                        }
                    }
                }
            }
            TabletSidebarItem("Settings", Icons.Outlined.Settings, collapsed, false) { model.settingsOpen = true }
        }
    }
}

@Composable
private fun TabletSidebarItem(label: String, icon: ImageVector, collapsed: Boolean, selected: Boolean, onClick: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Surface(
        color = if (selected) scheme.secondaryContainer else androidx.compose.ui.graphics.Color.Transparent,
        contentColor = if (selected) scheme.onSecondaryContainer else scheme.onSurface,
        shape = RoundedCornerShape(14.dp),
        modifier = Modifier.fillMaxWidth().selectable(selected, onClick = onClick, role = Role.Tab),
    ) {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.width(52.dp), contentAlignment = Alignment.Center) {
                Icon(icon, if (collapsed) L.t(label) else null, modifier = Modifier.size(24.dp))
            }
            SidebarLabel(!collapsed) {
                Text(L.t(label), modifier = Modifier.padding(end = 8.dp), style = MaterialTheme.typography.titleMedium, maxLines = 1)
            }
        }
    }
}

@Composable
private fun SidebarLabel(visible: Boolean, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    AnimatedVisibility(
        visible = visible,
        modifier = modifier,
        enter = fadeIn(tween(160, delayMillis = 65)) + expandHorizontally(tween(250), expandFrom = Alignment.Start),
        exit = fadeOut(tween(120)) + shrinkHorizontally(tween(250), shrinkTowards = Alignment.Start),
    ) { content() }
}

@Composable
private fun DeviceList(model: AppModel, tablet: Boolean, selected: UUID? = null, listState: LazyListState = rememberLazyListState()) {
    nexus.android.files.DevicesScreen(
        devices = model.nearby,
        trusted = model.trusted,
        status = model.status,
        presence = { id -> model.hub.presenceOf(id)?.takeIf { it != nexus.android.core.PresenceKind.Active }?.let(PhonePresence::label) },
        displayPlatform = { id -> model.deviceCard(id)?.platform },
        onAdd = { model.select("Add device") },
        onOpen = model::openDevice,
        onBlocked = { model.select("Blocked devices") },
        battery = { id -> model.deviceCard(id)?.details?.let { BatteryBadge(it) } },
        selectedDevice = selected,
        listState = listState,
        top = {
            findPlayingItem(model.findPlaying, model::stopLocalFind)
            thisPhoneItem(model.deviceName, model.localFacts, tablet)
        },
    )
}

@Composable
private fun TabletDevices(model: AppModel, landscape: Boolean) {
    val listState = rememberLazyListState()
    val selected = model.openedDevice?.takeIf { model.area == "Device" && model.trusted.any { record -> record.id == it && record.trust == TRUST_TRUSTED } }
    LaunchedEffect(model.area, selected) {
        if (model.area == "Device" && selected == null) model.select("Confirm devices")
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val workspaceWidth = maxWidth.value.toInt()
        if (tabletSplitDevices(workspaceWidth, landscape)) {
            val listTarget = tabletDeviceListWidth(workspaceWidth).dp
            val listWidth by animateDpAsState(
                targetValue = if (selected == null) maxWidth else listTarget,
                animationSpec = tween(320),
                label = "deviceListWidth",
            )
            var lastSelected by remember { mutableStateOf<UUID?>(null) }
            LaunchedEffect(selected) { if (selected != null) lastSelected = selected }
            val detailId = selected ?: lastSelected
            val detailWidth = (maxWidth - listTarget).coerceAtLeast(0.dp)
            Box(Modifier.fillMaxSize().clipToBounds()) {
                Box(Modifier.width(listWidth).fillMaxHeight()) {
                    DeviceList(model, tablet = true, selected = selected, listState = listState)
                }
                AnimatedVisibility(
                    visible = selected != null,
                    modifier = Modifier.align(Alignment.CenterEnd).width(detailWidth).fillMaxHeight(),
                    enter = slideInHorizontally(tween(320)) { it } + fadeIn(tween(220)),
                    exit = slideOutHorizontally(tween(320)) { it } + fadeOut(tween(180)),
                ) {
                    if (detailId != null) {
                        Surface(color = MaterialTheme.colorScheme.background, modifier = Modifier.fillMaxSize()) {
                            Row(Modifier.fillMaxSize()) {
                                VerticalDivider()
                                Box(Modifier.weight(1f).fillMaxHeight()) {
                                    AnimatedContent(
                                        targetState = detailId,
                                        transitionSpec = { fadeIn(tween(180)) togetherWith fadeOut(tween(140)) },
                                        label = "deviceDetail",
                                    ) { id ->
                                        key(id) { DeviceArea(model, id, tablet = true) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            AnimatedContent(
                targetState = selected,
                transitionSpec = {
                    when {
                        initialState == null && targetState != null -> deviceOpenTransition()
                        initialState != null && targetState == null -> deviceBackTransition()
                        else -> fadeIn(tween(160)) togetherWith fadeOut(tween(140))
                    }
                },
                label = "devicePage",
            ) { id ->
                if (id == null) {
                    DeviceList(model, tablet = true, listState = listState)
                } else {
                    key(id) { DeviceArea(model, id, tablet = true) }
                }
            }
        }
    }
}

private fun deviceOpenTransition(): ContentTransform =
    (slideInHorizontally(tween(340)) { it } + fadeIn(tween(220))) togetherWith
        (slideOutHorizontally(tween(340)) { -it / 4 } + fadeOut(tween(180)))

private fun deviceBackTransition(): ContentTransform =
    (slideInHorizontally(tween(340)) { -it / 4 } + fadeIn(tween(220))) togetherWith
        (slideOutHorizontally(tween(340)) { it } + fadeOut(tween(180)))

private fun tabletPageLabel(page: String) = when (page) {
    "Virtual display" -> "Display"
    "Remote camera" -> "Camera"
    "Remote audio" -> "Microphone"
    else -> page
}

@Composable
private fun TabletWorkspace(model: AppModel, section: TabletSection, startSound: () -> Unit) {
    val pages = section.visiblePages(model.pageVisibility)
    if (pages.isEmpty()) return
    key(section, pages) {
        val selected = pages.indexOf(model.area).coerceAtLeast(0)
        val pager = rememberPagerState(initialPage = selected) { pages.size }
        val scope = rememberCoroutineScope()
        LaunchedEffect(pager, selected) {
            if (pager.settledPage != selected) pager.scrollToPage(selected)
            snapshotFlow { pager.settledPage }.drop(1).collect { page ->
                if (TabletSection.of(model.area) == section) model.select(pages[page])
            }
        }
        Column(Modifier.fillMaxSize()) {
            if (pages.size > 1) SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
                pages.forEachIndexed { index, page ->
                    SegmentedButton(selected = pager.targetPage == index, onClick = { scope.launch { pager.animateScrollToPage(index) } },
                        shape = SegmentedButtonDefaults.itemShape(index, pages.size), icon = {}) { Text(L.t(tabletPageLabel(page)), maxLines = 1) }
                }
            }
            HorizontalPager(state = pager, modifier = Modifier.weight(1f)) { index ->
                when (val page = pages[index]) {
                    "Remote desktop", "Virtual display" -> Page {
                        item {
                            val virtual = page == "Virtual display"
                            DisplayCard(model.display, virtual = virtual, extra = {
                                DisplayDirectSection(model, virtual)
                            })
                        }
                    }
                    "Notifications" -> TabletNotifications(model.hub)
                    "Calls" -> TabletCalls(model.hub)
                    "Phone data" -> TabletPhoneData(model.hub)
                    else -> MediaPage(model, startSound, tabletPage = page)
                }
            }
        }
    }
}

/** Devices › a device: its own page, with Find going through this phone's Bluetooth and network. */
@Composable
private fun DeviceArea(model: AppModel, id: UUID, tablet: Boolean) {
    val live = model.nearby.firstOrNull { it.id == id }
    val record = model.trusted.firstOrNull { it.id == id }
    val presence = model.hub.presenceOf(id)?.takeIf { it != nexus.android.core.PresenceKind.Active }?.let(PhonePresence::label)
    val platform = live?.platform ?: record?.platform.orEmpty()
    val card = model.deviceCard(id)
    val presentedPlatform = card?.platform ?: platform
    val status = listOfNotNull(
        live?.let { nexus.android.files.deviceLine(it, presentedPlatform) } ?: listOf(L.t(nexus.android.files.platformLabel(presentedPlatform)), L.t("Offline")).joinToString(" · "),
        presence,
    ).joinToString(" · ")
    val computer = !platform.equals("ios", true) && !platform.equals("android", true)
    val directCard: (@Composable () -> Unit)? = model.direct?.let { direct ->
        if (nexus.android.direct.showsDirectCard(direct, live)) {
            { nexus.android.direct.DirectCard(direct, live, model::requestDirect) }
        } else null
    }
    val visibility = model.pageVisibility
    val actions = buildList {
        if (visibility.shows(WindowFeature.Files)) add(DeviceAction("File transfer", "Files", Icons.Filled.AttachFile))
        if (tablet) {
            val middle = if (computer) TabletSection.Screen else TabletSection.Phone
            middle.visiblePages(visibility).firstOrNull()?.let { add(DeviceAction(it, middle.label, middle.icon)) }
            val media = TabletSection.Media.visiblePages(visibility)
            val mediaPage = if (computer) media.firstOrNull() else "Sound".takeIf { it in media }
            mediaPage?.let { add(DeviceAction(it, "Media", TabletSection.Media.icon)) }
        } else if (computer) {
            if (visibility.shows(Section.Remote)) add(DeviceAction(Section.Remote.area, "Remote", Section.Remote.icon))
            if (visibility.shows(Section.Media)) add(DeviceAction(Section.Media.area, "Media", Section.Media.icon))
        }
    }
    DevicePage(
        name = live?.name ?: record?.name.orEmpty(),
        platform = presentedPlatform,
        status = status,
        card = card,
        find = { FindSoundButton(online = live?.online == true, ringing = id in model.findsOut, onPlay = { model.playFind(id) }, onStop = { model.stopRemoteFind(id) }) },
        actions = {
            if (actions.isNotEmpty()) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    actions.forEach { action ->
                        FilledTonalButton(
                            onClick = { model.select(action.area, fromDevice = id) },
                            modifier = Modifier.weight(1f).heightIn(min = 64.dp),
                            contentPadding = androidx.compose.foundation.layout.PaddingValues(6.dp),
                        ) {
                            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Icon(action.icon, contentDescription = null)
                                Text(L.t(action.label), textAlign = TextAlign.Center)
                            }
                        }
                    }
                }
            }
        },
        direct = directCard,
        connection = {
            nexus.android.device.ConnectionQualityCard(
                quality = model.deviceQuality,
                online = live?.online == true,
                checking = model.qualityChecking,
                failed = model.qualityFailed,
                check = model::checkQuality,
            )
        },
        permissions = {
            val permissions = buildList {
                add(FeatureHub.DevicePermission.Clipboard to "Shared clipboard")
                if (!computer && tablet) add(FeatureHub.DevicePermission.Notifications to "Notifications from this device")
                if (computer || tablet) add(FeatureHub.DevicePermission.Links to "Receive links and text from this device")
                if (computer) {
                    add(FeatureHub.DevicePermission.Calls to "Calls")
                    add(FeatureHub.DevicePermission.Messages to "Messages")
                }
            }
            Group(permissions.size) { index ->
                val (kind, title) = permissions[index]
                ToggleRow(L.t(title), null, model.hub.allows(kind, id)) { model.hub.setPermission(kind, id, it) }
            }
        },
        onRemove = {
            model.removeTrust(id)
            model.select("Confirm devices")
        },
        onBlock = {
            model.block(id)
            model.select("Confirm devices")
        },
    )
}

@Composable
private fun SharePage(model: AppModel, onSend: () -> Unit, onSendPhotos: () -> Unit, onAllRecent: () -> Unit, tablet: Boolean = false) {
    // AnimatedContent can keep this page composed briefly while the section leaves.
    val pages = model.pageVisibility.sharePages
    if (pages.isEmpty()) return
    key(pages) {
        SharePager(model, pages, onSend, onSendPhotos, onAllRecent, tablet)
    }
}

@Composable
private fun SharePager(model: AppModel, pages: List<WindowFeature>, onSend: () -> Unit, onSendPhotos: () -> Unit, onAllRecent: () -> Unit, tablet: Boolean) {
    val area = model.area
    val shown = pages.indexOfFirst { it.shareArea == area }
    val pager = rememberPagerState(initialPage = shown.coerceAtLeast(0)) { pages.size }
    val scope = rememberCoroutineScope()
    LaunchedEffect(pager, shown) {
        if (shown < 0) return@LaunchedEffect
        // Apply navigation from the device card before publishing page swipes back to the model.
        if (pager.settledPage != shown) pager.scrollToPage(shown)
        snapshotFlow { pager.settledPage }.drop(1).collect { page ->
            if (Section.of(model.area) == Section.Share) {
                pages.getOrNull(page)?.shareArea?.takeIf { it != model.area }?.let { model.select(it) }
            }
        }
    }
    Column(Modifier.fillMaxSize()) {
        if (pages.size > 1) {
            SingleChoiceSegmentedButtonRow(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            ) {
                pages.forEachIndexed { index, feature ->
                    SegmentedButton(
                        selected = pager.targetPage == index,
                        onClick = { scope.launch { pager.animateScrollToPage(index) } },
                        shape = SegmentedButtonDefaults.itemShape(index, pages.size),
                        icon = {},
                    ) { Text(L.t(if (tablet && feature == WindowFeature.Links) "Handoff" else feature.label), maxLines = 1) }
                }
            }
        }
        HorizontalPager(state = pager, modifier = Modifier.weight(1f), beyondViewportPageCount = 1) { page ->
            when (pages[page].shareArea) {
                "Clipboard sync" -> ClipboardScreen(
                    enabled = model.clipboardEnabled,
                    onEnabled = { model.clipboardEnabled = it },
                    peerNames = model.clipboardPeers,
                    status = model.status,
                    history = model.clipboardHistory,
                    footer = clipboardFooter(model),
                    onPaste = model::pasteClipboard,
                    onCopy = model::copyHistory,
                    onDelete = model::deleteClipboardItem,
                    onClear = model::clearClipboardHistory,
                )
                "Activity handoff" -> HandoffScreen(
                    computers = model.hub.handoffPeers(),
                    history = model.hub.handoffHistory,
                    draft = model.hub.handoffDraft,
                    onDraft = { model.hub.handoffDraft = it },
                    status = model.status,
                    onPaste = model.hub::pasteDraft,
                    onSend = model.hub::sendHandoff,
                    onOpen = model.hub::openHistoryLink,
                    onCopy = model.hub::copyHandoffText,
                    onDelete = model.hub::deleteHandoff,
                    onClear = model.hub::clearHandoffHistory,
                )
                else -> FilesPage(model, onSend, onSendPhotos, onAllRecent, tablet)
            }
        }
    }
}

@Composable
private fun FilesPage(
    model: AppModel,
    onSend: () -> Unit,
    onSendPhotos: () -> Unit,
    onAllRecent: () -> Unit,
    tablet: Boolean,
) {
    val activity = LocalContext.current as? Activity
    // A tablet can become a narrow window while dragging from another app in split-screen mode.
    val dropEnabled = tablet || (model.hub.tabletClient && activity?.isInMultiWindowMode == true)
    val recipient by rememberUpdatedState(model.nearby.firstOrNull { it.id == model.selectedId && it.trust == TRUST_TRUSTED && it.canSendFiles }?.id)
    var dragging by remember { mutableStateOf(false) }
    val target = remember(activity, model) {
        object : DragAndDropTarget {
            override fun onEntered(event: DragAndDropEvent) { dragging = true }
            override fun onExited(event: DragAndDropEvent) { dragging = false }
            override fun onEnded(event: DragAndDropEvent) { dragging = false }
            override fun onDrop(event: DragAndDropEvent): Boolean {
                dragging = false
                val id = recipient ?: return false
                val drag = event.toAndroidDragEvent()
                val clip = drag.clipData ?: return false
                val files = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }.filter { it.scheme == "content" || it.scheme == "file" }
                if (files.isEmpty()) return false
                val permissions = runCatching { activity?.requestDragAndDropPermissions(drag) }.getOrNull()
                model.sendDropped(files, id) { activity?.runOnUiThread { permissions?.release() } }
                return true
            }
        }
    }
    val dropModifier = if (dropEnabled && recipient != null) Modifier.dragAndDropTarget(
        shouldStartDragAndDrop = { recipient != null }, target = target,
    ) else Modifier
    Box(Modifier.fillMaxSize().then(dropModifier)) {
        FileTransferScreen(
            devices = model.nearby,
            selectedId = model.selectedId,
            onSelect = { model.selectedId = it },
            transfers = model.transfers.values.toList(),
            recent = model.recent,
            status = model.status,
            startupError = model.startupError,
            bluetoothNote = model.bluetoothNote,
            onSend = onSend,
            onSendPhotos = onSendPhotos,
            onCancel = model::cancel,
            onDismiss = model::dismiss,
            onOpen = model::openSaved,
            onAllRecent = onAllRecent,
            tablet = tablet,
            dropPanel = if (dropEnabled) {
                {
                    Surface(
                        color = if (dragging) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceContainerLow,
                        modifier = Modifier.fillMaxWidth(),
                        shape = MaterialTheme.shapes.medium,
                    ) {
                        Box(Modifier.fillMaxWidth().heightIn(min = 88.dp).padding(12.dp), contentAlignment = Alignment.Center) {
                            Text(L.t("Drop files here"), textAlign = TextAlign.Center, style = MaterialTheme.typography.titleMedium)
                        }
                    }
                }
            } else null,
        )
    }
}

@Composable
private fun RemotePage(model: AppModel) {
    val hub = model.hub
    val peers = hub.remotePeers()
    val selected = hub.remoteSelection ?: peers.firstOrNull()?.id
    RemoteScreen(
        computers = peers,
        selection = selected,
        onSelect = { hub.remoteSelection = it },
        state = selected?.let { hub.remoteStates[it] },
        error = selected?.let(hub::remoteError),
        command = { feature, action, value ->
            selected?.takeIf { id -> hub.remotePeers().any { it.id == id } }?.let { hub.command(feature, action, value, it) }
        },
        refresh = hub::refreshRemote,
        openTrackpad = hub::openTrackpad,
        showControls = model.pageVisibility.shows(WindowFeature.Controls),
        showTrackpad = model.pageVisibility.shows(WindowFeature.Trackpad),
    )
}

@Composable
private fun MediaPage(model: AppModel, onPhoneSound: () -> Unit, tabletPage: String? = null) {
    val device = model.mediaDevice
    val hub = model.hub
    val visibility = model.pageVisibility
    val camera = tabletPage?.let { it == "Remote camera" } ?: visibility.shows(WindowFeature.Camera)
    val microphone = tabletPage?.let { it == "Remote audio" } ?: visibility.shows(WindowFeature.Microphone)
    val captureMatches = device == null || device == model.captureDevice
    val soundMatches = device == null || device == hub.soundSourceId
    val readySoundPeers = hub.soundPeers()
    val soundPeers = if (device != null && readySoundPeers.none { it.id == device }) {
        val target = model.nearby.firstOrNull { it.id == device && it.trust == TRUST_TRUSTED }
        if (target == null) readySoundPeers else listOf(SoundPeer(target.id, target.name, ready = false)) + readySoundPeers
    } else readySoundPeers
    Page {
        if (camera || microphone) item {
            SectionTitle(L.t(if (camera && microphone) "Camera and microphone" else if (camera) "Camera" else "Microphone"))
        }
        if (camera) item {
            CameraScreen(
                if (captureMatches) model.cameraDetail else "Not connected.",
                captureMatches && model.cameraOn,
                captureMatches && model.cameraConnected,
            ) { if (device == null || device == model.captureDevice) model.stopCamera() }
        }
        if (microphone) item {
            AudioScreen(
                if (captureMatches) model.audioDetail else "Not connected.",
                captureMatches && model.microphoneOn,
                captureMatches && model.microphoneConnected,
                model.micLevel,
            ) { if (device == null || device == model.captureDevice) model.stopMicrophone() }
        }
        if (tabletPage?.let { it == "Sound" } ?: visibility.shows(WindowFeature.Sound)) {
            item { SectionTitle(L.t("Sound")) }
            item {
                ComputerSoundCard(soundMatches && hub.soundPlaying, hub.soundSource, hub.soundDetail.takeIf { soundMatches }) {
                    if (device == null || device == hub.soundSourceId) hub.stopSound()
                }
            }
            item {
                PhoneSoundCard(
                    supported = PhoneSoundShare.supported,
                    sending = hub.phoneSending,
                    computers = soundPeers,
                    target = device ?: hub.soundTarget,
                    exactTarget = device != null,
                    onTarget = {
                        if (model.mediaDevice != null) model.mediaDevice = it
                        hub.chooseSoundTarget(it)
                    },
                    muteWhileSending = hub.muteWhileSending,
                    onMute = hub::changeMuteWhileSending,
                    onStart = onPhoneSound,
                    sendingElsewhere = device != null && hub.phoneSending && hub.soundTarget != device,
                    onStop = hub::stopPhoneSound,
                )
            }
        }
        if (tabletPage == null && visibility.shows(WindowFeature.Display)) {
            item { SectionTitle(L.t("Display")) }
            item {
                DisplayCard(model.display, device, extra = {
                    DisplayDirectSection(model, virtual = true, only = device)
                })
            }
        }
    }
}

/** The six pairing digits, large enough to read next to the other screen. */
@Composable
private fun PairingCodeText(code: String) {
    Text(code, style = MaterialTheme.typography.displaySmall, fontFamily = FontFamily.Monospace)
}

@Composable
private fun Dialogs(model: AppModel, onChooseFolder: () -> Unit) {
    model.pairing?.takeIf { !model.confirming }?.let { prompt ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text(L.f("Pair with %@", prompt.name)) },
            text = {
                Column {
                    if (prompt.code.isNotEmpty()) {
                        PairingCodeText(prompt.code)
                        Text(L.f("%@ shows a code too. Accept only if both codes match: another device on this network can take the same name.", prompt.name))
                    }
                    Text(prompt.fingerprint.take(16), style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
                    Text(L.t("Accept asks for this phone's fingerprint, face, or passcode."))
                }
            },
            confirmButton = { TextButton(onClick = model::allowPairing) { Text(L.t("Accept")) } },
            dismissButton = { TextButton(onClick = model::rejectPairing) { Text(L.t("Decline")) } },
        )
    }
    model.pairingCode?.takeIf { model.pairing == null }?.let { notice ->
        AlertDialog(
            onDismissRequest = model::closePairingCode,
            title = { Text(L.f("Pairing with %@", notice.name)) },
            text = {
                Column {
                    PairingCodeText(notice.code)
                    Text(L.f("Check that %@ shows the same code, then allow it there. If the codes differ, reject it there: another device is answering in its place.", notice.name))
                }
            },
            confirmButton = { TextButton(onClick = model::closePairingCode) { Text(L.t("Close")) } },
        )
    }
    model.incoming?.let { offer ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text(L.t("Incoming file")) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(L.f("%@ wants to send %@.", offer.peer, offer.name))
                    // Where it goes, and a way to change that before accepting, as on the iPhone.
                    Text(L.f("Save to %@", L.t(model.saveFolderLabel)), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    TextButton(onClick = onChooseFolder, contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp)) {
                        Text(L.t("Choose folder"))
                    }
                    // Files are the one thing a device that was never confirmed here may send, after this question.
                    if (model.trusted.none { it.id == offer.device && it.trust == TRUST_TRUSTED }) {
                        Text(L.t("This device is not confirmed. Accept only if you know it."), color = MaterialTheme.colorScheme.error)
                    }
                }
            },
            confirmButton = { TextButton(onClick = model::acceptIncoming) { Text(L.t("Accept")) } },
            dismissButton = { TextButton(onClick = model::declineIncoming) { Text(L.t("Decline")) } },
        )
    }
    if (model.shareOpen) {
        AlertDialog(
            onDismissRequest = model::dismissShare,
            title = { Text(L.t("Send to")) },
            text = {
                Column {
                    if (model.shareDevices.isEmpty()) {
                        Text(
                            if (model.devices.any { it.trust == TRUST_TRUSTED }) {
                                L.t("No trusted computer is on this network.")
                            } else {
                                L.t("Confirm a device on the Devices tab first.")
                            },
                        )
                    } else {
                        model.shareDevices.forEach { device ->
                            ItemRow(
                                title = device.name,
                                detail = DeviceLines.send(device).joinToString(" · ") { L.t(it) },
                                icon = platformIcon(presentationPlatform(device.platform, device.capabilities)),
                                online = device.online,
                                onClick = { model.sendShared(device.id) },
                            )
                        }
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = model::dismissShare) { Text(L.t("Cancel")) } },
        )
    }
}

/** Everything computers sent to this phone, from the bell. Opening it marks it all as looked at. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun InboxSheet(model: AppModel, onDismiss: () -> Unit) {
    LaunchedEffect(model.hub.inbox) { model.hub.seenAll() }
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth().padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(L.t("Notifications"), style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(horizontal = 24.dp))
            InboxScreen(model.hub.inbox, model.hub::act) { model.hub.clearAll() }
        }
    }
}

/** All recent transfers, from All on the Files page. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RecentSheet(model: AppModel, onDismiss: () -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 560.dp)
                .verticalScroll(rememberScrollState())
                .padding(start = 16.dp, end = 16.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(L.t("Recent transfers"), style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(horizontal = 8.dp))
            if (model.recent.isEmpty()) Note(L.t("Files sent and received show up here.")) else RecentTransfers(model.recent)
        }
    }
}

/**
 * Settings slide up from the bottom: the phone name, the save folder, the language, what computers may read,
 * Do Not Disturb, background work, then Feedback, About, Debug settings, and the Log.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsSheet(model: AppModel, onChooseFolder: () -> Unit, tablet: Boolean) {
    val context = LocalContext.current
    val hub = model.hub
    // The page inside Settings, or null for the list. The names are keys.
    var page by remember { mutableStateOf<String?>(null) }
    var asking by remember { mutableStateOf<String?>(null) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        asking?.let { feature -> hub.setShare(feature, hub.allowed(feature)) }
        asking = null
    }
    fun toggle(feature: String, on: Boolean) {
        if (!on || hub.allowed(feature)) {
            hub.setShare(feature, on)
            return
        }
        if (feature == FeatureName.NOTIFICATIONS) {
            hub.setShare(feature, true)
            runCatching { context.startActivity(NotificationRelay.settings(context)) }
            return
        }
        asking = feature
        permission.launch(hub.permissions(feature))
    }
    BackHandler(enabled = page != null) { page = null }
    ModalBottomSheet(onDismissRequest = { model.settingsOpen = false }) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(key(page) { rememberScrollState() })
                .padding(start = 16.dp, end = 16.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            val shown = page
            if (shown != null) {
                Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                    IconButton(onClick = { page = null }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = L.t("Back")) }
                    Text(L.t(shown), style = MaterialTheme.typography.headlineSmall)
                }
                when (shown) {
                    "Sections in the Nexus window" -> WindowCustomization(model, tablet)
                    "Calls & messages" -> CallsMessagesSettings(hub, ::toggle)
                    "Debug settings" -> {
                        Group(1) {
                            ToggleRow(
                                L.t("Nexus Direct only"),
                                L.t("For testing. Restart Nexus on both devices to apply."),
                                model.directOnly,
                                onChange = model::chooseDirectOnly,
                            )
                        }
                        if (model.directOnlyError) {
                            Text(L.t("Could not save the Nexus Direct setting."), color = MaterialTheme.colorScheme.error)
                        }
                    }
                    "Feedback" -> FeedbackSettings()
                    "About" -> AboutSettings()
                    else -> LogSettings(model.logs)
                }
                return@Column
            }
            Text(L.t("Settings"), style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(horizontal = 8.dp))
            SectionTitle(L.t(if (tablet) "This tablet" else "This phone"))
            Group(1) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = model.nameDraft,
                        onValueChange = { model.nameDraft = it },
                        label = { Text(L.t("Name")) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    FilledTonalButton(onClick = { model.renameDevice(model.nameDraft) }, enabled = model.nameDraft.isNotBlank()) { Text(L.t("Save name")) }
                }
            }
            SectionTitle(L.t("Save folder"))
            Group(1) {
                ItemRow(
                    title = L.t(model.saveFolderLabel),
                    detail = L.t("Incoming files are saved here."),
                    trailing = { FilledTonalButton(onClick = onChooseFolder) { Text(L.t("Choose folder")) } },
                )
            }
            Group(1) {
                NavRow(L.t("Sections in the Nexus window"), Icons.Filled.SwapHoriz) {
                    page = "Sections in the Nexus window"
                }
            }
            SectionTitle(L.t("Language"))
            val choices = listOf(L.SYSTEM to L.t("System"), L.ENGLISH to "English", L.RUSSIAN to "Русский")
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                choices.forEachIndexed { index, (value, label) ->
                    SegmentedButton(
                        selected = model.languageChoice == value,
                        onClick = { model.chooseLanguage(value) },
                        shape = SegmentedButtonDefaults.itemShape(index, choices.size),
                        icon = {},
                    ) { Text(label, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis) }
                }
            }
            SectionTitle(L.t("Access for this phone"))
            val notificationsAllowed = NotificationRelay.granted(context)
            Group(4) { index ->
                when (index) {
                    0 -> ToggleRow(L.t("Photos"), null, hub.sharePhotos, icon = Icons.Filled.Photo) { toggle(FeatureName.PHOTOS, it) }
                    1 -> ToggleRow(L.t("Contacts"), null, hub.shareContacts, icon = Icons.Filled.Contacts) { toggle(FeatureName.CONTACTS, it) }
                    2 -> ToggleRow(L.t("Calendar"), null, hub.shareCalendar, icon = Icons.Filled.CalendarMonth) { toggle(FeatureName.CALENDAR, it) }
                    else -> ToggleRow(
                        L.t("Notifications"),
                        if (hub.shareNotifications && !notificationsAllowed) L.t("Allow notification access for Nexus in Android settings.") else null,
                        hub.shareNotifications,
                        icon = Icons.Filled.Notifications,
                    ) { toggle(FeatureName.NOTIFICATIONS, it) }
                }
            }
            if (hub.shareNotifications && !notificationsAllowed) {
                TextButton(onClick = { runCatching { context.startActivity(NotificationRelay.settings(context)) } }) { Text(L.t("Open notification access")) }
            }
            Box(Modifier.padding(top = 8.dp))
            Group(1) { NavRow(L.t("Calls & messages"), Icons.Filled.Phone) { page = "Calls & messages" } }
            SectionTitle(L.t("Quiet mode"))
            val quietAllowed = hub.quietAllowed()
            Group(1) {
                ToggleRow(
                    L.t("Share Do Not Disturb"),
                    if (hub.shareQuiet && !quietAllowed) L.t("Allow Do Not Disturb access for Nexus in Android settings.") else L.t("Keep Do Not Disturb in sync with trusted devices."),
                    hub.shareQuiet,
                    icon = Icons.Filled.DoNotDisturbOn,
                ) { on ->
                    hub.changeShareQuiet(on)
                    if (on && !hub.quietAllowed()) runCatching { context.startActivity(hub.quietSettings()) }
                }
            }
            if (hub.shareQuiet && !quietAllowed) {
                TextButton(onClick = { runCatching { context.startActivity(hub.quietSettings()) } }) { Text(L.t("Open Do Not Disturb access")) }
            }
            SectionTitle(L.t("Background"))
            BackgroundSettings(model)
            Box(Modifier.padding(top = 8.dp))
            val rows = listOfNotNull("Feedback", "About".takeIf { BuildConfig.SHOW_DONATE })
            Group(rows.size) { index ->
                when (rows[index]) {
                    "Feedback" -> NavRow(L.t("Feedback"), Icons.Filled.Email) { page = "Feedback" }
                    else -> NavRow(L.t("About"), Icons.Filled.Favorite) { page = "About" }
                }
            }
            val version = remember {
                runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() ?: "?"
            }
            // Check for updates: its own card under About, with the version in it.
            if (BuildConfig.SELF_UPDATE) {
                Box(Modifier.padding(top = 8.dp))
                UpdateSection(version) { model.updateWouldInterrupt() }
                Box(Modifier.padding(top = 8.dp))
            }
            Group(2) { index ->
                if (index == 0) {
                    NavRow(L.t("Debug settings"), Icons.Filled.Build) { page = "Debug settings" }
                } else {
                    NavRow(L.t("Log"), Icons.AutoMirrored.Filled.ListAlt) { page = "Log" }
                }
            }
            if (!BuildConfig.SELF_UPDATE) {
                Text(
                    L.f("Version %@", version),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth().padding(top = 16.dp),
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
            }
        }
    }
}

/** Share from this phone › Calls & messages: the three phone-side switches and their permissions. */
@Composable
private fun CallsMessagesSettings(hub: FeatureHub, toggle: (String, Boolean) -> Unit) {
    val context = LocalContext.current
    val appSettings = {
        runCatching {
            context.startActivity(
                android.content.Intent(
                    android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    android.net.Uri.parse("package:${context.packageName}"),
                ).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
        Unit
    }
    Note(L.t("Calls and messages go only to trusted computers that are allowed for this phone."))
    Group(3) { index ->
        when (index) {
            0 -> ToggleRow(
                L.t("Calls"),
                L.t("Answer, decline, and end calls from trusted computers."),
                hub.shareCalls,
                icon = Icons.Filled.Phone,
            ) { toggle(FeatureName.CALLS, it) }
            1 -> ToggleRow(
                L.t("Call history"),
                L.t("Show this phone's call log on trusted computers."),
                hub.shareCallHistory,
                icon = Icons.Filled.History,
            ) { toggle(CallSharing.HISTORY, it) }
            else -> ToggleRow(
                L.t("Messages"),
                L.t("Read and send SMS from trusted computers."),
                hub.shareMessages,
                icon = Icons.Filled.Message,
            ) { toggle(FeatureName.MESSAGES, it) }
        }
    }
    if (hub.shareCalls && !NotificationRelay.granted(context)) {
        Note(L.t("Calls in apps need notification access."))
        TextButton(onClick = { runCatching { context.startActivity(NotificationRelay.settings(context)) } }) {
            Text(L.t("Open notification access"))
        }
    }
    if (hub.shareCalls && !CallSharing.callsAllowed(context)) {
        Note(L.t("Allow Phone permissions for calls in Android settings."))
        TextButton(onClick = appSettings) { Text(L.t("Open app settings")) }
    }
    if (hub.shareCallHistory && !CallSharing.historyAllowed(context)) {
        Note(L.t("Allow call log permission in Android settings."))
        TextButton(onClick = appSettings) { Text(L.t("Open app settings")) }
    }
    if (hub.shareMessages && !nexus.android.messages.SmsSharing.allowed(context)) {
        Note(L.t("Allow SMS permissions for messages in Android settings."))
        TextButton(onClick = appSettings) { Text(L.t("Open app settings")) }
    }
    Note(L.t("Nexus does not mark SMS as read or delete them. SMS sent through Nexus may not appear in the messaging app."))
}

@Composable
private fun WindowCustomization(model: AppModel, tablet: Boolean) {
    Note(L.t("Choose the pages and features shown in the Nexus window."))
    if (tablet) {
        // Keep the same section order as the sidebar and the iPad settings.
        TabletSection.entries.filter { it != TabletSection.Devices }.forEach { section ->
            section.customizationSection?.let { WindowSectionCustomization(model, it, tablet = true) }
                ?: TabletWindowSectionCustomization(model, section)
        }
    } else {
        Section.entries.filter { it != Section.Devices }.forEach { section ->
            WindowSectionCustomization(model, section, tablet = false)
        }
    }
}

@Composable
private fun TabletWindowSectionCustomization(model: AppModel, section: TabletSection) {
    val visibility = model.pageVisibility
    Group(section.pages.size + 1) { index ->
        if (index == 0) ToggleRow(L.t(section.label), null, visibility.tabletEnabled(section), icon = section.icon) {
            model.customize(model.pageVisibility.withTabletSection(section, it))
        } else {
            val page = section.pages[index - 1]
            ToggleRow(L.t(tabletPageLabel(page)), null, visibility.tabletEnabled(page), enabled = visibility.tabletEnabled(section)) {
                model.customize(model.pageVisibility.withTabletPage(page, it))
            }
        }
    }
}

@Composable
private fun WindowSectionCustomization(model: AppModel, section: Section, tablet: Boolean) {
    val visibility = model.pageVisibility
    val features = if (tablet && section == Section.Media) section.features.filter { it != WindowFeature.Display } else section.features
    Group(features.size + 1) { index ->
        if (index == 0) {
            ToggleRow(L.t(section.label), null, visibility.enabled(section), icon = section.icon) {
                model.customize(model.pageVisibility.withSection(section, it))
            }
        } else {
            val feature = features[index - 1]
            ToggleRow(L.t(feature.label), null, visibility.enabled(feature), enabled = visibility.enabled(section)) {
                model.customize(model.pageVisibility.withFeature(feature, it))
            }
        }
    }
}

/** Settings › Log: connections, pairings, transfers, and errors, oldest first, with Copy for a bug report. */
@Composable
private fun LogSettings(logs: List<LogLine>) {
    val context = LocalContext.current
    if (logs.isEmpty()) {
        Empty(Icons.AutoMirrored.Filled.ListAlt, L.t("No messages yet"), L.t("Connections, pairings, transfers, and errors show up here."))
        return
    }
    TextButton(onClick = {
        val text = logs.joinToString("\n") { it.head + it.text }
        context.getSystemService(android.content.ClipboardManager::class.java)?.setPrimaryClip(android.content.ClipData.newPlainText("Nexus log", text))
        android.widget.Toast.makeText(context, L.t("Log copied"), android.widget.Toast.LENGTH_SHORT).show()
    }) { Text(L.t("Copy log")) }
    Card {
        logs.forEach { line ->
            Text(line.head + L.t(line.text), style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace))
        }
    }
}

private const val BOOSTY_URL = "https://boosty.to/un1u6ky/donate"
private const val TRIBUTE_URL = "https://web.tribute.tg/d/UwQ"

/**
 * Settings › About: the two donation pages in the browser. When nothing opens, the link is shown to copy by hand.
 * Check for updates is its own card in the Settings list, under About.
 */
@Composable
private fun AboutSettings() {
    val context = LocalContext.current
    var failed by remember { mutableStateOf<String?>(null) }
    val open = { url: String ->
        failed = if (runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(url))) }.isSuccess) null else url
    }
    Group(2) { index ->
        when (index) {
            0 -> ItemRow(title = "Boosty", detail = L.t("Support Nexus"), icon = Icons.Filled.Favorite, onClick = { open(BOOSTY_URL) })
            else -> ItemRow(title = "Tribute", detail = L.t("Support Nexus"), icon = Icons.Filled.Favorite, onClick = { open(TRIBUTE_URL) })
        }
    }
    Note(failed?.let { L.f("Couldn't open the page. The link is %@", it) } ?: L.t("Nexus is free. If it helps you, you can support its development."))
}

private const val FEEDBACK_ADDRESS = "nexus_app_feedback@proton.me"

/** Settings › Feedback: a mail to the Nexus address, or the address on the clipboard. */
@Composable
private fun FeedbackSettings() {
    val context = LocalContext.current
    Group(2) { index ->
        when (index) {
            0 -> ItemRow(
                title = L.t("Write an email"),
                detail = FEEDBACK_ADDRESS,
                icon = Icons.Filled.Email,
                onClick = {
                    val version = runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() ?: "?"
                    val body = "\n\n—\nNexus $version, Android ${android.os.Build.VERSION.RELEASE}, ${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}"
                    val uri = android.net.Uri.parse(
                        "mailto:$FEEDBACK_ADDRESS?subject=" + android.net.Uri.encode("Nexus feedback (Android)") + "&body=" + android.net.Uri.encode(body),
                    )
                    runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_SENDTO, uri)) }
                        .onFailure { android.widget.Toast.makeText(context, L.t("No mail app on this phone. Copy the address instead."), android.widget.Toast.LENGTH_LONG).show() }
                },
            )
            else -> ItemRow(
                title = L.t("Copy address"),
                icon = Icons.Filled.ContentCopy,
                onClick = {
                    context.getSystemService(android.content.ClipboardManager::class.java)
                        ?.setPrimaryClip(android.content.ClipData.newPlainText("Nexus", FEEDBACK_ADDRESS))
                    android.widget.Toast.makeText(context, L.t("Address copied"), android.widget.Toast.LENGTH_SHORT).show()
                },
            )
        }
    }
    Note(L.t("Found a bug or have an idea? Write to us. Say which devices you use and what happened."))
}

@Composable
private fun BackgroundSettings(model: AppModel) {
    val context = LocalContext.current
    Group(1) {
        ToggleRow(
            L.t("Keep running in the background"),
            if (model.background) {
                L.t("Files, the clipboard from computers, and Find device keep working off screen. A notification stays in the shade, with Send clipboard.")
            } else {
                L.t("Off screen, Nexus stops five minutes after you leave it.")
            },
            model.background,
        ) { model.changeBackground(it) }
    }
    if (model.background && !BackgroundWork.unrestricted(context)) {
        TextButton(onClick = { BackgroundWork.askUnrestricted(context) }) { Text(L.t("Allow background work")) }
    }
    if (model.background && BackgroundWork.xiaomi()) {
        Note(L.t("On Xiaomi, Redmi, and POCO also turn on Autostart and set Battery saver to No restrictions for Nexus."))
        TextButton(onClick = { BackgroundWork.openAppSettings(context) }) { Text(L.t("Open app settings")) }
    }
}

private fun clipboardFooter(model: AppModel): String {
    if (!model.clipboardEnabled) return L.t("Clipboard sync is off.")
    val peers = model.clipboardPeers
    if (peers.isNotEmpty()) {
        return L.f(
            "Android does not read the clipboard in the background. Tap Paste, or Send clipboard in the Nexus notification, to send what you copied to %@.",
            peers.joinToString(", "),
        )
    }
    return if (model.devices.any { it.trust == TRUST_TRUSTED }) {
        L.t("No trusted computer is on this network.")
    } else {
        L.t("Confirm a device on the Devices tab first.")
    }
}
