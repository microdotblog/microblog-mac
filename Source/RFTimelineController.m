//
//  RFTimelineController.m
//  Snippets for Mac
//
//  Created by Manton Reece on 9/21/15.
//  Copyright © 2015 Riverfold Software. All rights reserved.
//

#import "RFTimelineController.h"
#import "RFAppDelegate.h"

#import "MBSimpleTimelineController.h"
#import "RFMenuCell.h"
#import "RFSeparatorCell.h"
#import "RFPostController.h"
#import "RFPostWindowController.h"
#import "RFAllPostsController.h"
#import "RFAllUploadsController.h"
#import "MBCategoriesController.h"
#import "RFRepliesController.h"
#import "RFBookshelvesController.h"
#import "MBMoviesController.h"
#import "RFConversationController.h"
#import "RFFriendsController.h"
#import "RFTopicController.h"
#import "RFDiscoverController.h"
#import "RFUserController.h"
#import "MBHighlightsController.h"
#import "MBReaderController.h"
#import "MBBookmarksController.h"
#import "RFRoundedImageView.h"
#import "SAMKeychain.h"
#import "RFConstants.h"
#import "NSString+Extras.h"
#import "RFSettings.h"
#import "RFAccount.h"
#import "RFMacros.h"
#import "RFClient.h"
#import "RFPost.h"
#import "RFStack.h"
#import "RFBookshelf.h"
#import "MBRestoreCursorView.h"
#import "MBTimelineBackgroundView.h"
#import "MBMessageBox.h"
#import "MBStatusBubbleView.h"
#import "MBLinkHoverBubble.h"
#import "RFAccountPopoverBox.h"
#import "NSObject+SharedTimeline.h"
#import "MBBooksWindowController.h"
#import "MBNotesController.h"
#import "NSImage+Extras.h"
#import "NSError+Extras.h"
#import "RFGoToUserController.h"
#import "NSAppearance+Extras.h"
#import <QuartzCore/QuartzCore.h>

static NSInteger const kSelectionTimeline = 0;
static NSInteger const kSelectionMentions = 1;
static NSInteger const kSelectionFavorites = 2;
static NSInteger const kSelectionDiscover = 3;
static NSInteger const kSelectionDivider1 = 4;
static NSInteger const kSelectionPosts = kTimelinePostsSidebarRow;
static NSInteger const kSelectionPages = 6;
static NSInteger const kSelectionUploads = 7;
static NSInteger const kSelectionCategories = 8;
static NSInteger const kSelectionDivider2 = 9;
static NSInteger const kSelectionReplies = 10;
static NSInteger const kSelectionBookshelves = 11;
static NSInteger const kSelectionMovies = 12;
static NSInteger const kSelectionNotes = 13;
static NSString* const kTimelineWindowFrameAutosaveName = @"TimelineWindow";
static BOOL const kReaderWindowEnabled = NO;

@interface RFTimelineController ()

@property (strong, nonatomic) NSView* contentWrapperView;
@property (strong, nonatomic) NSView* timelineLayoutView;
@property (strong, nonatomic) NSVisualEffectView* toolbarScrimView;
@property (strong, nonatomic) MBMessageBox* messageBox;
@property (strong, nonatomic) MBMessageBox* crosspostingBanner;
@property (strong, nonatomic) NSLayoutConstraint* overlayTopConstraint;
@property (strong, nonatomic) NSLayoutConstraint* statusBubbleHeightConstraint;
@property (strong, nonatomic) NSLayoutConstraint* statusProgressDetailTopConstraint;
@property (strong, nonatomic) NSLayoutConstraint* statusProgressCompactTopConstraint;
@property (strong, nonatomic) WebView* initialHybridWebView;
@property (strong, nonatomic) WebView* signInWebView;
@property (assign, nonatomic) BOOL shouldSignInForTimeline;
@property (assign, nonatomic) BOOL applicationWasInactive;
@property (assign, nonatomic) BOOL hasCompletedInitialHybridLoad;
@property (strong, nonatomic) MBLinkHoverBubble* linkHoverBubble;
@property (strong, nonatomic) NSTrackingArea* linkHoverTrackingArea;
@property (weak, nonatomic) WebView* hoveredWebView;

- (void) completeInitialHybridLoad;

@end

@implementation RFTimelineController

- (instancetype) init
{
	self = [super initWithWindowNibName:@"Timeline"];
	if (self) {
		self.navigationStack = [[RFStack alloc] init];
		self.checkSeconds = @5;
		self.booksWindowControllers = [NSMutableArray array];
		self.cachedUsernames = [NSMutableSet set];
		self.shouldSignInForTimeline = YES;
	}

	return self;
}

- (void) windowDidLoad
{
	[super windowDidLoad];

	[self setupWindowAppearance];
	[self setupWindowViews];
	[self setupToolbarViews];
	[self setupSidebar];
	[self setupToolbar];
	[self setupWindowFrameAutosave];
	[self setupFullScreen];
	[self setupTable];
	[self setupSplitView];
	[self setupWebView];
	[self setupUser];
	[self setupNotifications];
}

- (void) setupWindowAppearance
{
	self.window.styleMask |= NSWindowStyleMaskFullSizeContentView;
	self.window.titlebarAppearsTransparent = YES;
	self.window.titleVisibility = NSWindowTitleHidden;
	self.window.toolbarStyle = NSWindowToolbarStyleUnified;
}

- (void) setupWindowFrameAutosave
{
	[self.window setFrameUsingName:kTimelineWindowFrameAutosaveName];
	self.window.frameAutosaveName = kTimelineWindowFrameAutosaveName;
}

- (void) setupWindowViews
{
	NSView* sidebar_view = [self makeSidebarView];
	[self setupContentView];
	NSView* content_view = [self makeContentWrapperView];

	self.sidebarController = [[NSViewController alloc] init];
	self.sidebarController.view = sidebar_view;

	self.contentController = [[NSViewController alloc] init];
	self.contentController.view = content_view;

	self.splitController = [[NSSplitViewController alloc] init];

	NSSplitViewItem* sidebar_item = [NSSplitViewItem sidebarWithViewController:self.sidebarController];
	sidebar_item.minimumThickness = 150.0;
	sidebar_item.maximumThickness = 320.0;
	sidebar_item.canCollapse = NO;
	sidebar_item.holdingPriority = 260.0;
	sidebar_item.allowsFullHeightLayout = YES;

	NSSplitViewItem* content_item = [NSSplitViewItem splitViewItemWithViewController:self.contentController];
	content_item.minimumThickness = 420.0;
	content_item.canCollapse = NO;
	content_item.allowsFullHeightLayout = NO;

	[self.splitController addSplitViewItem:sidebar_item];
	[self.splitController addSplitViewItem:content_item];
	self.splitController.splitView.dividerStyle = NSSplitViewDividerStyleThin;
	self.splitView = self.splitController.splitView;

	self.window.contentViewController = self.splitController;
	[self.splitView setPosition:230.0 ofDividerAtIndex:0];
}

- (NSView *) makeContentWrapperView
{
	NSView* content_view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, self.window.contentView.bounds.size.width - 230, self.window.contentView.bounds.size.height)];
	content_view.translatesAutoresizingMaskIntoConstraints = NO;
	self.contentWrapperView = content_view;

	[content_view addSubview:self.containerView];

	NSVisualEffectView* scrim_view = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
	scrim_view.translatesAutoresizingMaskIntoConstraints = NO;
	scrim_view.blendingMode = NSVisualEffectBlendingModeWithinWindow;
	scrim_view.material = NSVisualEffectMaterialHeaderView;
	scrim_view.state = NSVisualEffectStateFollowsWindowActiveState;
	scrim_view.hidden = YES;
	self.toolbarScrimView = scrim_view;
	[content_view addSubview:scrim_view];

	self.linkHoverBubble = [[MBLinkHoverBubble alloc] initWithFrame:NSZeroRect];
	[content_view addSubview:self.linkHoverBubble];
	[NSLayoutConstraint activateConstraints:@[
		[self.linkHoverBubble.leadingAnchor constraintEqualToAnchor:content_view.leadingAnchor constant:14],
		[self.linkHoverBubble.bottomAnchor constraintEqualToAnchor:content_view.safeAreaLayoutGuide.bottomAnchor constant:-14],
		[self.linkHoverBubble.trailingAnchor constraintLessThanOrEqualToAnchor:content_view.trailingAnchor constant:-14],
		[self.linkHoverBubble.widthAnchor constraintLessThanOrEqualToConstant:450]
	]];

	[NSLayoutConstraint activateConstraints:@[
		[self.containerView.leadingAnchor constraintEqualToAnchor:content_view.leadingAnchor],
		[self.containerView.trailingAnchor constraintEqualToAnchor:content_view.trailingAnchor],
		[self.containerView.topAnchor constraintEqualToAnchor:content_view.topAnchor],
		[self.containerView.bottomAnchor constraintEqualToAnchor:content_view.bottomAnchor],
		[scrim_view.leadingAnchor constraintEqualToAnchor:content_view.leadingAnchor],
		[scrim_view.trailingAnchor constraintEqualToAnchor:content_view.trailingAnchor],
		[scrim_view.topAnchor constraintEqualToAnchor:content_view.topAnchor],
		[scrim_view.bottomAnchor constraintEqualToAnchor:content_view.safeAreaLayoutGuide.topAnchor]
	]];

	return content_view;
}

- (BOOL) shouldExtendContentUnderToolbar
{
	return ((self.selectedTimeline == kSelectionTimeline) || (self.selectedTimeline == kSelectionMentions));
}

- (void) updateToolbarScrimVisibility
{
	self.toolbarScrimView.hidden = ![self shouldExtendContentUnderToolbar];
}

- (NSView *) makeSidebarView
{
	MBRestoreCursorView* sidebar_view = [[MBRestoreCursorView alloc] initWithFrame:NSMakeRect(0, 0, 230, self.window.contentView.bounds.size.height)];
	sidebar_view.translatesAutoresizingMaskIntoConstraints = NO;

	NSScrollView* scroll_view = [[NSScrollView alloc] initWithFrame:NSInsetRect(sidebar_view.bounds, -1, -1)];
	scroll_view.translatesAutoresizingMaskIntoConstraints = NO;
	scroll_view.autohidesScrollers = YES;
	scroll_view.hasVerticalScroller = YES;
	scroll_view.hasHorizontalScroller = NO;
	scroll_view.usesPredominantAxisScrolling = NO;
	scroll_view.horizontalLineScroll = 36;
	scroll_view.verticalLineScroll = 36;
	scroll_view.horizontalPageScroll = 10;
	scroll_view.verticalPageScroll = 10;
	scroll_view.drawsBackground = NO;
	scroll_view.borderType = NSNoBorder;
	[sidebar_view addSubview:scroll_view];

	self.tableView = [[NSTableView alloc] initWithFrame:sidebar_view.bounds];
	self.tableView.allowsExpansionToolTips = YES;
	self.tableView.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
	self.tableView.allowsColumnReordering = NO;
	self.tableView.allowsColumnSelection = YES;
	self.tableView.allowsColumnResizing = NO;
	self.tableView.allowsMultipleSelection = NO;
	self.tableView.autosaveTableColumns = NO;
	self.tableView.rowHeight = 30;
	self.tableView.intercellSpacing = NSMakeSize(5, 2);
	self.tableView.headerView = nil;
	self.tableView.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular;
	if (@available(macOS 11.0, *)) {
		self.tableView.style = NSTableViewStyleSourceList;
	}

	NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"SidebarColumn"];
	column.width = 219;
	column.minWidth = 40;
	column.maxWidth = 1000;
	column.resizingMask = NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask;
	[self.tableView addTableColumn:column];

	scroll_view.documentView = self.tableView;

	[NSLayoutConstraint activateConstraints:@[
		[scroll_view.leadingAnchor constraintEqualToAnchor:sidebar_view.leadingAnchor constant:-1],
		[scroll_view.trailingAnchor constraintEqualToAnchor:sidebar_view.trailingAnchor constant:2],
		[scroll_view.topAnchor constraintEqualToAnchor:sidebar_view.topAnchor constant:-1],
		[scroll_view.bottomAnchor constraintEqualToAnchor:sidebar_view.bottomAnchor constant:1]
	]];

	return sidebar_view;
}

- (void) setupContentView
{
	self.containerView = [[MBTimelineBackgroundView alloc] initWithFrame:NSMakeRect(230, 0, self.window.contentView.bounds.size.width - 230, self.window.contentView.bounds.size.height)];
	self.containerView.translatesAutoresizingMaskIntoConstraints = NO;

	self.timelineLayoutView = [[NSView alloc] initWithFrame:NSZeroRect];
	self.timelineLayoutView.translatesAutoresizingMaskIntoConstraints = NO;
	[self.containerView addSubview:self.timelineLayoutView];

	MBMessageBox* message_box = [[MBMessageBox alloc] initWithFrame:NSZeroRect];
	message_box.translatesAutoresizingMaskIntoConstraints = NO;
	message_box.boxType = NSBoxCustom;
	message_box.borderType = NSLineBorder;
	message_box.titlePosition = NSNoTitle;
	message_box.hidden = YES;
	self.messageBox = message_box;
	[self.containerView addSubview:message_box];

	NSView* message_content = message_box.contentView;
	self.messageField = [NSTextField labelWithString:@"1 new post"];
	self.messageField.translatesAutoresizingMaskIntoConstraints = NO;
	self.messageField.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
	self.messageField.textColor = [NSColor colorNamed:@"color_notification_text"];
	[message_content addSubview:self.messageField];

	NSButton* refresh_button = [[NSButton alloc] initWithFrame:NSZeroRect];
	refresh_button.translatesAutoresizingMaskIntoConstraints = NO;
	refresh_button.bezelStyle = NSBezelStyleRounded;
	refresh_button.bordered = NO;
	refresh_button.transparent = YES;
	refresh_button.target = self;
	refresh_button.action = @selector(refreshTimeline:);
	[message_content addSubview:refresh_button];

	self.messageSpinner = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
	self.messageSpinner.translatesAutoresizingMaskIntoConstraints = NO;
	self.messageSpinner.indeterminate = YES;
	self.messageSpinner.displayedWhenStopped = NO;
	self.messageSpinner.bezeled = NO;
	self.messageSpinner.controlSize = NSControlSizeSmall;
	self.messageSpinner.style = NSProgressIndicatorStyleSpinning;
	self.messageSpinner.wantsLayer = YES;
	[message_content addSubview:self.messageSpinner];

	self.messageTopConstraint = [message_box.topAnchor constraintEqualToAnchor:self.containerView.topAnchor constant:-1];
	self.timelineLeftConstraint = [self.timelineLayoutView.leadingAnchor constraintEqualToAnchor:self.containerView.leadingAnchor];
	self.timelineRightConstraint = [self.timelineLayoutView.trailingAnchor constraintEqualToAnchor:self.containerView.trailingAnchor];

	[NSLayoutConstraint activateConstraints:@[
		[message_box.leadingAnchor constraintEqualToAnchor:self.containerView.leadingAnchor constant:-1],
		[message_box.trailingAnchor constraintEqualToAnchor:self.containerView.trailingAnchor constant:1],
		self.messageTopConstraint,
		[message_box.heightAnchor constraintEqualToConstant:34],
		self.timelineLeftConstraint,
		self.timelineRightConstraint,
		[self.timelineLayoutView.topAnchor constraintEqualToAnchor:message_box.bottomAnchor],
		[self.timelineLayoutView.bottomAnchor constraintEqualToAnchor:self.containerView.bottomAnchor],
		[refresh_button.leadingAnchor constraintEqualToAnchor:message_content.leadingAnchor],
		[refresh_button.trailingAnchor constraintEqualToAnchor:message_content.trailingAnchor],
		[refresh_button.topAnchor constraintEqualToAnchor:message_content.topAnchor],
		[refresh_button.bottomAnchor constraintEqualToAnchor:message_content.bottomAnchor],
		[self.messageField.leadingAnchor constraintEqualToAnchor:message_content.leadingAnchor constant:7],
		[self.messageField.centerYAnchor constraintEqualToAnchor:message_content.centerYAnchor],
		[self.messageField.trailingAnchor constraintLessThanOrEqualToAnchor:self.messageSpinner.leadingAnchor constant:-8],
		[self.messageSpinner.trailingAnchor constraintEqualToAnchor:message_content.trailingAnchor constant:-8],
		[self.messageSpinner.centerYAnchor constraintEqualToAnchor:message_content.centerYAnchor],
		[self.messageSpinner.widthAnchor constraintEqualToConstant:16],
		[self.messageSpinner.heightAnchor constraintEqualToConstant:16]
	]];
}

- (void) setupToolbarViews
{
	RFAccountPopoverBox* profile_box = [[RFAccountPopoverBox alloc] initWithFrame:NSMakeRect(0, 0, 102, 40)];
	profile_box.boxType = NSBoxCustom;
	profile_box.borderType = NSNoBorder;
	profile_box.titlePosition = NSNoTitle;
	self.profileBox = profile_box;

	NSView* profile_content = profile_box.contentView;
	self.profileImageView = [[RFRoundedImageView alloc] initWithFrame:NSZeroRect];
	self.profileImageView.translatesAutoresizingMaskIntoConstraints = NO;
	self.profileImageView.imageScaling = NSImageScaleProportionallyDown;
	[profile_content addSubview:self.profileImageView];

	self.usernameField = [NSTextField labelWithString:@"@test"];
	self.usernameField.translatesAutoresizingMaskIntoConstraints = NO;
	self.usernameField.lineBreakMode = NSLineBreakByClipping;
	[profile_content addSubview:self.usernameField];

	self.switchAccountView = [[NSImageView alloc] initWithFrame:NSZeroRect];
	self.switchAccountView.translatesAutoresizingMaskIntoConstraints = NO;
	self.switchAccountView.wantsLayer = YES;
	self.switchAccountView.alphaValue = 0.7;
	self.switchAccountView.image = [NSImage imageNamed:@"down_arrow"];
	self.switchAccountView.imageScaling = NSImageScaleProportionallyDown;
	[profile_content addSubview:self.switchAccountView];

	NSLayoutConstraint* arrow_width_constraint = [self.switchAccountView.widthAnchor constraintEqualToConstant:16];
	profile_box.triangleWidthConstraint = arrow_width_constraint;

	[NSLayoutConstraint activateConstraints:@[
		[self.profileImageView.leadingAnchor constraintEqualToAnchor:profile_content.leadingAnchor constant: 4],
		[self.profileImageView.centerYAnchor constraintEqualToAnchor:profile_content.centerYAnchor],
		[self.profileImageView.widthAnchor constraintEqualToConstant:20],
		[self.profileImageView.heightAnchor constraintEqualToConstant:20],
		[self.usernameField.leadingAnchor constraintEqualToAnchor:self.profileImageView.trailingAnchor constant:5],
		[self.usernameField.centerYAnchor constraintEqualToAnchor:self.profileImageView.centerYAnchor],
		[self.switchAccountView.leadingAnchor constraintEqualToAnchor:self.usernameField.trailingAnchor constant:2],
		[self.switchAccountView.trailingAnchor constraintEqualToAnchor:profile_content.trailingAnchor constant:-5],
		[self.switchAccountView.centerYAnchor constraintEqualToAnchor:profile_content.centerYAnchor],
		arrow_width_constraint,
		[self.switchAccountView.heightAnchor constraintEqualToConstant:19]
	]];
	[profile_box setupAccountPopover];

	NSView* status_wrapper = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 86)];
	status_wrapper.translatesAutoresizingMaskIntoConstraints = NO;
	status_wrapper.alphaValue = 0.0;
	status_wrapper.hidden = YES;
	self.statusBubble = status_wrapper;
	[self.contentWrapperView addSubview:status_wrapper positioned:NSWindowAbove relativeTo:nil];

	MBStatusBubbleView* bubble_view = [[MBStatusBubbleView alloc] initWithFrame:status_wrapper.bounds];
	bubble_view.translatesAutoresizingMaskIntoConstraints = NO;
	[status_wrapper addSubview:bubble_view];

	NSTextField* status_field = [NSTextField labelWithString:@"status message"];
	status_field.translatesAutoresizingMaskIntoConstraints = NO;
	status_field.lineBreakMode = NSLineBreakByTruncatingTail;
	status_field.font = [NSFont labelFontOfSize:[NSFont systemFontSize]];
	status_field.textColor = [NSColor colorNamed:@"color_notification_text"];
	bubble_view.statusMessageTextField = status_field;
	[bubble_view addSubview:status_field];

	NSTextField* detail_field = [NSTextField labelWithString:@""];
	detail_field.translatesAutoresizingMaskIntoConstraints = NO;
	detail_field.lineBreakMode = NSLineBreakByTruncatingTail;
	detail_field.font = [NSFont labelFontOfSize:[NSFont systemFontSize]];
	detail_field.textColor = [NSColor secondaryLabelColor];
	self.statusDetailTextField = detail_field;
	bubble_view.statusDetailTextField = detail_field;
	[bubble_view addSubview:detail_field];

	self.statusProgressIndicator = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
	self.statusProgressIndicator.translatesAutoresizingMaskIntoConstraints = NO;
	self.statusProgressIndicator.indeterminate = NO;
	self.statusProgressIndicator.controlSize = NSControlSizeSmall;
	self.statusProgressIndicator.style = NSProgressIndicatorStyleBar;
	self.statusProgressIndicator.minValue = 0.0;
	self.statusProgressIndicator.maxValue = 1.0;
	self.statusProgressIndicator.wantsLayer = YES;
	[bubble_view addSubview:self.statusProgressIndicator];

	self.statusBubbleHeightConstraint = [status_wrapper.heightAnchor constraintEqualToConstant:86];
	self.statusProgressDetailTopConstraint = [self.statusProgressIndicator.topAnchor constraintEqualToAnchor:detail_field.bottomAnchor constant:11];
	self.statusProgressCompactTopConstraint = [self.statusProgressIndicator.topAnchor constraintEqualToAnchor:status_field.bottomAnchor constant:11];

	[NSLayoutConstraint activateConstraints:@[
		[status_wrapper.trailingAnchor constraintEqualToAnchor:self.contentWrapperView.trailingAnchor constant:-8],
		[status_wrapper.bottomAnchor constraintEqualToAnchor:self.contentWrapperView.bottomAnchor constant:-8],
		[status_wrapper.widthAnchor constraintEqualToConstant:320],
		self.statusBubbleHeightConstraint,
		[bubble_view.leadingAnchor constraintEqualToAnchor:status_wrapper.leadingAnchor],
		[bubble_view.trailingAnchor constraintEqualToAnchor:status_wrapper.trailingAnchor],
		[bubble_view.topAnchor constraintEqualToAnchor:status_wrapper.topAnchor],
		[bubble_view.bottomAnchor constraintEqualToAnchor:status_wrapper.bottomAnchor],
		[status_field.leadingAnchor constraintEqualToAnchor:bubble_view.leadingAnchor constant:15],
		[status_field.trailingAnchor constraintEqualToAnchor:bubble_view.trailingAnchor constant:-15],
		[status_field.topAnchor constraintEqualToAnchor:bubble_view.topAnchor constant:15],
		[detail_field.leadingAnchor constraintEqualToAnchor:status_field.leadingAnchor],
		[detail_field.trailingAnchor constraintEqualToAnchor:status_field.trailingAnchor],
		[detail_field.topAnchor constraintEqualToAnchor:status_field.bottomAnchor constant:6],
		[self.statusProgressIndicator.leadingAnchor constraintEqualToAnchor:status_field.leadingAnchor],
		[self.statusProgressIndicator.trailingAnchor constraintEqualToAnchor:status_field.trailingAnchor],
		self.statusProgressDetailTopConstraint,
		[self.statusProgressIndicator.heightAnchor constraintEqualToConstant:8]
	]];
}

- (void) setupToolbar
{
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"TimelineToolbar"];

    [toolbar setAllowsUserCustomization:NO];
    [toolbar setAutosavesConfiguration:NO];
    [toolbar setDisplayMode:NSToolbarDisplayModeIconOnly];
    [toolbar setDelegate:self];

    [self.window setToolbar:toolbar];
	self.window.toolbarStyle = NSWindowToolbarStyleUnified;

	[self hidePublishingStatus:NO];
}

- (void) setupFullScreen
{
	self.window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
}

- (void) setupTable
{
	[self.tableView registerNib:[[NSNib alloc] initWithNibNamed:@"MenuCell" bundle:nil] forIdentifier:@"MenuCell"];
	[self.tableView registerNib:[[NSNib alloc] initWithNibNamed:@"SeparatorCell" bundle:nil] forIdentifier:@"SeparatorCell"];
	self.tableView.delegate = self;
	self.tableView.dataSource = self;
    self.tableView.refusesFirstResponder = YES;
    self.tableView.enclosingScrollView.automaticallyAdjustsContentInsets = YES;
    self.tableView.enclosingScrollView.contentInsets = NSEdgeInsetsMake (5, 0, 0, 0);
}

- (void) setupSplitView
{
	[self.splitView setAutosaveName:@"TimelineSplitView"];
}

- (void) setupWebView
{
	self.messageTopConstraint.constant = -35;
	self.messageBox.hidden = YES;

	[self showTimeline:nil];
}

- (void) setupWebDelegates:(WebView *)webView
{
	webView.frameLoadDelegate = self;
	webView.policyDelegate = self;
	webView.resourceLoadDelegate = self;
	webView.UIDelegate = self;
}

- (void) setupUser
{
	self.selectedAccount = [RFSettings defaultAccount];

	NSString* username = [RFSettings stringForKey:kAccountUsername];
	NSString* gravatar_url = [RFSettings stringForKey:kAccountGravatarURL];

	self.usernameField.stringValue = [NSString stringWithFormat:@"@%@", username];
	[self.profileImageView loadFromURL:gravatar_url];

	self.usernameField.nextResponder = self.profileBox;

	if ([NSAppearance rf_isDarkMode]) {
		self.switchAccountView.image = [NSImage imageNamed:@"down_arrow_darkmode"];
	}
	self.switchAccountView.hidden = ([RFSettings accounts].count <= 1);
}

- (void) setupNotifications
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(timelineDidScroll:) name:NSScrollViewWillStartLiveScrollNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(postWasFavoritedNotification:) name:kPostWasFavoritedNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(postWasUnfavoritedNotification:) name:kPostWasUnfavoritedNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(tagsDidUpdateNotification:) name:kTagsDidUpdateNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showConversationNotification:) name:kShowConversationNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sharePostNotification:) name:kSharePostNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(popNavigationNotification:) name:kPopNavigationNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showUserFollowingNotification:) name:kShowUserFollowingNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showUserProfileNotification:) name:kShowUserProfileNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showDiscoverTopicNotification:) name:kShowDiscoverTopicNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showHighlightsNotification:) name:kShowHighlightsNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshTimelineNotification:) name:kRefreshTimelineNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(checkTimelineNotification:) name:kCheckTimelineNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(switchAccountNotification:) name:kSwitchAccountNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshAccountsNotification:) name:kRefreshAccountsNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(hideCrosspostingBanner:) name:kSignOutNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(darkModeAppearanceDidChangeNotification:) name:kDarkModeAppearanceDidChangeNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(openBookshelfNotification:) name:kOpenBookshelfNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appDidBecomeActiveNotification:) name:NSApplicationDidBecomeActiveNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appDidResignActiveNotification:) name:NSApplicationDidResignActiveNotification object:nil];

//	[NSUserNotificationCenter defaultUserNotificationCenter].delegate = self;
}

- (void) setupTimer
{
	[self.checkTimer invalidate];
	self.checkTimer = [NSTimer scheduledTimerWithTimeInterval:self.checkSeconds.floatValue target:self selector:@selector(checkPostsFromTimer:) userInfo:nil repeats:NO];
	self.checkSeconds = @120; // in case it fails, bump to higher default
}

- (void) setupSidebar
{
	self.sidebarItems = [NSMutableArray array];

	[self.sidebarItems addObject:@(kSelectionTimeline)];
	[self.sidebarItems addObject:@(kSelectionMentions)];
	[self.sidebarItems addObject:@(kSelectionFavorites)];
	[self.sidebarItems addObject:@(kSelectionDiscover)];
	[self.sidebarItems addObject:@(kSelectionDivider1)];

	if ([RFSettings hasSnippetsBlog] && ![RFSettings prefersExternalBlog]) {
		[self.sidebarItems addObject:@(kSelectionPosts)];
		[self.sidebarItems addObject:@(kSelectionPages)];
		[self.sidebarItems addObject:@(kSelectionUploads)];
		[self.sidebarItems addObject:@(kSelectionCategories)];
		[self.sidebarItems addObject:@(kSelectionDivider2)];
	}

	[self.sidebarItems addObject:@(kSelectionReplies)];
	[self.sidebarItems addObject:@(kSelectionBookshelves)];
	[self.sidebarItems addObject:@(kSelectionMovies)];
	[self.sidebarItems addObject:@(kSelectionNotes)];
}

#pragma mark -

- (void) keyDown:(NSEvent *)event
{
	if ([[event characters] isEqualToString:@"\r"]) {
		if ([self.selectedPostID length] > 0) {
			[self showConversationWithPostID:self.selectedPostID];
		}
	}
	else {
		[super keyDown:event];
	}
}

- (void) moveUp:(id)sender
{
	NSString* js;

	NSString* last_selected_id = nil;
	if ([self.selectedPostID length] > 0) {
		last_selected_id = self.selectedPostID;

		// select previous
		js = [NSString stringWithFormat:@"var div = document.getElementById('post_%@');\
			var next_div = div.previousElementSibling;\
			if (next_div && next_div.classList.contains('post')) {\
				next_div.classList.add('is_selected');\
			};", self.selectedPostID];
	}
	else {
		// select first
		js = @"var div = document.querySelector('.post');\
			div.classList.add('is_selected');";
	}

	[[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
	[self updateSelectionFromMove];

	// deselect last if changed
	if (last_selected_id && ![last_selected_id isEqualToString:self.selectedPostID]) {
		[self setSelected:NO withPostID:last_selected_id];
	}
}

- (void) moveDown:(id)sender
{
	NSString* js;

	NSString* last_selected_id = nil;
	if ([self.selectedPostID length] > 0) {
		last_selected_id = self.selectedPostID;

		// select next
		js = [NSString stringWithFormat:@"var div = document.getElementById('post_%@');\
   var next_div = div.nextElementSibling;\
   if (next_div && next_div.classList.contains('post')) {\
	next_div.classList.add('is_selected');\
   };", self.selectedPostID];
	}
	else {
		// select first
		js = @"var div = document.querySelector('.post');\
  div.classList.add('is_selected');";
	}

	[[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
	[self updateSelectionFromMove];

	// deselect last if changed
	if (last_selected_id && ![last_selected_id isEqualToString:self.selectedPostID]) {
		[self setSelected:NO withPostID:last_selected_id];
	}
}

- (void) windowDidBecomeKey:(NSNotification *)notification
{
	NSIndexSet* indexes = [self.tableView selectedRowIndexes];
	[self.tableView reloadData];
	[self.tableView selectRowIndexes:indexes byExtendingSelection:NO];
	if (!self.statusBubble.hidden) {
		MBStatusBubbleView* bubble = [[self.statusBubble subviews] firstObject];
		[bubble setWindowActive:YES];
	}

	[self applyForegroundJS:[self currentWebView]];
}

- (void) windowDidResignKey:(NSNotification *)notification
{
	[self hideHoveredLink];
	NSIndexSet* indexes = [self.tableView selectedRowIndexes];
	[self.tableView reloadData];
	[self.tableView selectRowIndexes:indexes byExtendingSelection:NO];
	if (!self.statusBubble.hidden) {
		MBStatusBubbleView* bubble = [[self.statusBubble subviews] firstObject];
		[bubble setWindowActive:NO];
	}

	[self applyBackgroundJS:[self currentWebView]];
}

- (void) timelineDidScroll:(NSNotification *)notification
{
	if ([notification.object isKindOfClass:[NSView class]]) {
		NSView* view = (NSView *)notification.object;
		if ([view isDescendantOf:[self currentWebView]]) {
			[self hideHoveredLink];
		}
	}
}

- (void) postWasFavoritedNotification:(NSNotification *)notification
{
	NSString* post_id = [notification.userInfo objectForKey:kPostNotificationPostIDKey];
	NSString* js = [NSString stringWithFormat:@"document.getElementById('post_%@')?.classList.add('is_favorite');", post_id];
	[[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
}

- (void) postWasUnfavoritedNotification:(NSNotification *)notification
{
	NSString* post_id = [notification.userInfo objectForKey:kPostNotificationPostIDKey];
	NSString* js = [NSString stringWithFormat:@"document.getElementById('post_%@')?.classList.remove('is_favorite');", post_id];
	[[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
}

- (void) tagsDidUpdateNotification:(NSNotification *)notification
{
	id bookmark_id = [notification.userInfo objectForKey:kTagsDidUpdateIDKey];
	NSString* new_tags = [notification.userInfo objectForKey:kTagsDidUpdateTagsKey];

	NSString* js = [NSString stringWithFormat:@"document.getElementById('tags_%@').textContent = \"Tags: %@\";", bookmark_id, new_tags];
	[[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
}

- (void) showConversationNotification:(NSNotification *)notification
{
	NSString* post_id = [notification.userInfo objectForKey:kPostNotificationPostIDKey];
	[self showConversationWithPostID:post_id];
}

- (void) sharePostNotification:(NSNotification *)notification
{
	NSString* post_id = [notification.userInfo objectForKey:kSharePostIDKey];
	[self showShareWithPostID:post_id];
}

- (void) showUserFollowingNotification:(NSNotification *)notification
{
	NSString* username = [notification.userInfo objectForKey:kShowUserFollowingUsernameKey];

	RFFriendsController* controller = [[RFFriendsController alloc] initWithUsername:username];
	[controller view];
	[self setupWebDelegates:controller.webView];

	[self pushViewController:controller];
}

- (void) showUserProfileNotification:(NSNotification *)notification
{
	NSString* username = [notification.userInfo objectForKey:kShowUserProfileUsernameKey];
	[self showProfileWithUsername:username];
}

- (void) showDiscoverTopicNotification:(NSNotification *)notification
{
	NSString* topic = [notification.userInfo objectForKey:kShowDiscoverTopicNameKey];
	[self showTopicsWithSearch:topic];
}

- (void) showHighlightsNotification:(NSNotification *)notification
{
	[self showHighlights];
}

- (void) refreshTimelineNotification:(NSNotification *)notification
{
	[self refreshTimeline:nil];
}

- (void) checkTimelineNotification:(NSNotification *)notification
{
	self.checkSeconds = @1;
	[self setupTimer];
}

- (void) appDidBecomeActiveNotification:(NSNotification *)notification
{
	if (self.applicationWasInactive) {
		self.shouldSignInForTimeline = YES;
		self.applicationWasInactive = NO;
	}
}

- (void) appDidResignActiveNotification:(NSNotification *)notification
{
	self.applicationWasInactive = YES;
}

- (void) switchAccountNotification:(NSNotification *)notification
{
	NSString* username = [notification.userInfo objectForKey:kSwitchAccountUsernameKey];
	[[NSUserDefaults standardUserDefaults] setObject:username forKey:kCurrentUsername];
	[self reloadForCurrentAccount];
}

- (void) retrySignInForAccount:(RFAccount *)account
{
	// Verification may replace the token while the initial web sign-in is still loading.
	// Leave other accounts, native panes, and open editors alone.
	if ([account.username isEqualToString:self.selectedAccount.username] && self.shouldSignInForTimeline && [self currentWebView] && !self.postController) {
		[self reloadForCurrentAccount];
	}
}

- (void) reloadForCurrentAccount
{
	// The server also checks the previous web session when accepting a new token.
	NSHTTPCookieStorage* storage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
	for (NSHTTPCookie* cookie in [storage cookiesForURL:[NSURL URLWithString:@"https://micro.blog/hybrid/signin"]]) {
		if ([cookie.name isEqualToString:@"rack.session"]) {
			[storage deleteCookie:cookie];
		}
	}

	[self setupUser];
	self.shouldSignInForTimeline = YES;
	[self showTimeline:nil];
}

- (void) refreshAccountsNotification:(NSNotification *)notification
{
	// see if current account was removed
	BOOL found = NO;
	NSArray* accounts = [RFSettings accounts];
	for (RFAccount* a in accounts) {
		if (self.selectedAccount && [a.username isEqualToString:self.selectedAccount.username]) {
			found = YES;
		}
	}

	if (!found) {
		[self reloadForCurrentAccount];
	}

	[self updateCrosspostingBanner];

	// add the arrow if we now have multiple accounts
	self.switchAccountView.hidden = ([RFSettings accounts].count <= 1);
	[self updateToolbarForSidebarSelection];
}

- (void) darkModeAppearanceDidChangeNotification:(NSNotification *)notification
{
	[self setupUser];
	[self setupCSS:[self currentWebView]];
	self.shouldSignInForTimeline = YES;
	[self showTimeline:nil];
}

- (void) popNavigationNotification:(NSNotification *)notification
{
	[self popViewController];
}

- (void) openBookshelfNotification:(NSNotification *)notification
{
	RFBookshelf* bookshelf = [notification.userInfo objectForKey:kOpenBookshelfKey];
	MBBooksWindowController* found_controller = nil;

	for (MBBooksWindowController* controller in self.booksWindowControllers) {
		if ([controller.bookshelf.bookshelfID isEqualToNumber:bookshelf.bookshelfID]) {
			found_controller = controller;
			break;
		}
	}

	if (found_controller) {
		[found_controller showWindow:nil];
		[found_controller fetchBooks];
	}
	else {
		MBBooksWindowController* books_controller = [[MBBooksWindowController alloc] initWithBookshelf:bookshelf];
		[books_controller showWindow:nil];

		[self.booksWindowControllers addObject:books_controller];
	}
}

#pragma mark -

- (IBAction) performClose:(id)sender
{
	[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
		self.postController.view.animator.alphaValue = 0.0;
	} completionHandler:^{
		[self.postController finishClose];
		[self.postController.view removeFromSuperview];
		self.postController = nil;
	}];
}

- (IBAction) showTimeline:(id)sender
{
	self.selectedTimeline = kSelectionTimeline;

	[self closeOverlays];

	BOOL should_sign_in = self.shouldSignInForTimeline;
	NSString* url;
	if (should_sign_in) {
		NSString* username = [RFSettings stringForKey:kAccountUsername];
		NSString* token = [SAMKeychain passwordForService:@"Micro.blog" account:username];

		CGFloat scroller_width = 0;
		if (NSScroller.preferredScrollerStyle == NSScrollerStyleLegacy) {
			scroller_width = [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
		}
		CGFloat pane_width = self.containerView.bounds.size.width;
		int timezone_minutes = 0;

		NSInteger text_size = [[NSUserDefaults standardUserDefaults] integerForKey:kTextSizePrefKey];
		if (text_size == 0) {
			text_size = kTextSizeMedium;
		}

		long darkmode = [NSAppearance rf_isDarkMode] ? 1 : 0;
		url = [NSString stringWithFormat:@"https://micro.blog/hybrid/signin?token=%@&width=%f&minutes=%d&desktop=1&fontsize=%ld&darkmode=%ld&fontsystem=1&show_actions=1&show_tags=1&plainjs=1", token, pane_width - scroller_width, timezone_minutes, (long)text_size, darkmode];
	}
	else {
		url = @"https://micro.blog/hybrid/timeline";
	}

	MBSimpleTimelineController* controller = [[MBSimpleTimelineController alloc] initWithURL:url];
	[controller view];
	[self setupWebDelegates:controller.webView];
	if (!self.hasCompletedInitialHybridLoad) {
		self.initialHybridWebView = controller.webView;
	}
	if (should_sign_in) {
		self.signInWebView = controller.webView;
	}
	[self showRootController:controller];
	[self updateCrosspostingBanner];

	[self selectSidebarRow:kSelectionTimeline];
	[self startLoadingSidebarRow:kSelectionTimeline];
	[controller loadURL];
}

- (IBAction) showMentions:(id)sender
{
	self.selectedTimeline = kSelectionMentions;

	[self closeOverlays];

	NSString* url = [NSString stringWithFormat:@"https://micro.blog/hybrid/mentions"];

	MBSimpleTimelineController* controller = [[MBSimpleTimelineController alloc] initWithURL:url];
	[controller view];
	[self setupWebDelegates:controller.webView];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionMentions];
	[self startLoadingSidebarRow:kSelectionMentions];
	[controller loadURL];
}

- (IBAction) showFavorites:(id)sender
{
	self.selectedTimeline = kSelectionFavorites;

	[self closeOverlays];

	MBBookmarksController* controller = [[MBBookmarksController alloc] init];
	[controller view];
	[self setupWebDelegates:controller.webView];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionFavorites];
	[self startLoadingSidebarRow:kSelectionFavorites];
}

- (IBAction) showDiscover:(id)sender
{
	self.selectedTimeline = kSelectionDiscover;

	[self closeOverlays];

	RFDiscoverController* controller = [[RFDiscoverController alloc] init];
	[controller view];
	[self setupWebDelegates:controller.webView];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionDiscover];
	[self startLoadingSidebarRow:kSelectionDiscover];
}

- (IBAction) showPosts:(id)sender
{
	self.selectedTimeline = kSelectionPosts;

	[self closeOverlays];

	RFAllPostsController* controller = [[RFAllPostsController alloc] initShowingPages:NO];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionPosts];
	[self startLoadingSidebarRow:kSelectionPosts];
}

- (IBAction) showPages:(id)sender
{
	self.selectedTimeline = kSelectionPages;

	[self closeOverlays];

	RFAllPostsController* controller = [[RFAllPostsController alloc] initShowingPages:YES];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionPages];
	[self startLoadingSidebarRow:kSelectionPages];
}

- (IBAction) showUploads:(id)sender
{
	self.selectedTimeline = kSelectionUploads;

	[self closeOverlays];

	RFAllUploadsController* controller = [[RFAllUploadsController alloc] init];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionUploads];
	[self startLoadingSidebarRow:kSelectionUploads];
}

- (IBAction) showCategories:(id)sender
{
	self.selectedTimeline = kSelectionCategories;

	[self closeOverlays];

	MBCategoriesController* controller = [[MBCategoriesController alloc] init];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionCategories];
	[self startLoadingSidebarRow:kSelectionCategories];
}

- (BOOL) canCreateNewCategory
{
	return (self.selectedTimeline == kSelectionCategories && [self.rootController isKindOfClass:[MBCategoriesController class]]);
}

- (void) newCategory:(id)sender
{
	if ([self.rootController isKindOfClass:[MBCategoriesController class]]) {
		[(MBCategoriesController *)self.rootController newCategory:sender];
	}
}

- (IBAction) showReplies:(id)sender
{
	self.selectedTimeline = kSelectionReplies;

	[self closeOverlays];

	RFRepliesController* controller = [[RFRepliesController alloc] init];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionReplies];
	[self startLoadingSidebarRow:kSelectionReplies];
}

- (IBAction) showBookshelves:(id)sender
{
	self.selectedTimeline = kSelectionBookshelves;

	[self closeOverlays];

	RFBookshelvesController* controller = [[RFBookshelvesController alloc] init];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionBookshelves];
	[self startLoadingSidebarRow:kSelectionBookshelves];
}

- (IBAction) showMovies:(id)sender
{
	self.selectedTimeline = kSelectionMovies;

	[self closeOverlays];

	MBMoviesController* controller = [[MBMoviesController alloc] init];
	[self showRootController:controller];

	[self selectSidebarRow:kSelectionMovies];
	[self startLoadingSidebarRow:kSelectionMovies];
}

- (IBAction) showNotes:(id)sender
{
	[self showNotesWithRefresh:YES];
}

- (void) showNotesWithRefresh:(BOOL)shouldRefresh
{
	self.selectedTimeline = kSelectionNotes;

	[self closeOverlays];

	if (self.notesController == nil) {
		self.notesController = [[MBNotesController alloc] init];
	}
	else if (shouldRefresh) {
		[self.notesController deselectAll];
		[self.notesController fetchNotes];
	}

	[self showRootController:self.notesController];

	[self selectSidebarRow:kSelectionNotes];
	[self startLoadingSidebarRow:kSelectionNotes];
}

- (void) showNotesAndStartNewNote
{
	[self showNotesWithRefresh:NO];
	[self.notesController startNewNote];
}

- (void) showNotesAndRecordAudioNote
{
	[self showNotesWithRefresh:NO];
	[self.notesController recordAudioNote];
}

- (IBAction) refreshTimeline:(id)sender
{
	if (self.selectedTimeline != kSelectionFavorites) {
		[self.messageSpinner startAnimation:nil];
	}

	if (self.selectedTimeline == kSelectionTimeline) {
		[self showTimeline:nil];
	}
	else if (self.selectedTimeline == kSelectionMentions) {
		[self showMentions:nil];
	}
	else if (self.selectedTimeline == kSelectionFavorites) {
		if ([self.rootController isKindOfClass:[MBBookmarksController class]]) {
			[(MBBookmarksController *)self.rootController refresh];
		}
		else {
			[self showFavorites:nil];
		}
	}
	else if (self.selectedTimeline == kSelectionDiscover) {
		[self showDiscover:nil];
	}
	else if (self.selectedTimeline == kSelectionPosts) {
		if ([self.rootController isKindOfClass:[RFAllPostsController class]]) {
			[(RFAllPostsController *)self.rootController refreshPosts];
		}
	}
	else if (self.selectedTimeline == kSelectionPages) {
		if ([self.rootController isKindOfClass:[RFAllPostsController class]]) {
			[(RFAllPostsController *)self.rootController fetchPosts];
		}
	}
	else if (self.selectedTimeline == kSelectionUploads) {
		if ([self.rootController isKindOfClass:[RFAllUploadsController class]]) {
			[(RFAllUploadsController *)self.rootController fetchUploads];
		}
	}
	else if (self.selectedTimeline == kSelectionCategories) {
		if ([self.rootController isKindOfClass:[MBCategoriesController class]]) {
			[(MBCategoriesController *)self.rootController fetchCategories];
		}
	}
	else if (self.selectedTimeline == kSelectionReplies) {
		if ([self.rootController isKindOfClass:[RFRepliesController class]]) {
			[(RFRepliesController *)self.rootController fetchReplies];
		}
	}
	else if (self.selectedTimeline == kSelectionNotes) {
		if ([self.rootController isKindOfClass:[MBNotesController class]]) {
			[(MBNotesController *)self.rootController fetchNotes];
		}
	}
	else if (self.selectedTimeline == kSelectionBookshelves) {
		if ([self.rootController isKindOfClass:[RFBookshelvesController class]]) {
			[(RFBookshelvesController *)self.rootController refresh];
		}
	}

	RFDispatchSeconds (1.5, ^{
		[self hideMessageField];
	});
}

- (IBAction) goToUser:(id)sender
{
	self.goToUserController = [[RFGoToUserController alloc] init];
	[self.window beginSheet:self.goToUserController.window completionHandler:^(NSModalResponse returnCode) {
        self.goToUserController = nil;
	}];
}

- (IBAction) goToProfile:(id)sender
{
	RFAccount* a = [RFSettings defaultAccount];
	if (a) {
		[[NSNotificationCenter defaultCenter] postNotificationName:kShowUserProfileNotification object:self userInfo:@{ kShowUserProfileUsernameKey: a.username }];
	}
}

- (IBAction) toggleBookmarkSummaries:(id)sender
{
	BOOL was_showing = [RFSettings boolForKey:kIsShowingBookmarkSummaries];
	[RFSettings setBool:!was_showing forKey:kIsShowingBookmarkSummaries];

	NSDictionary* params = @{
		@"summaries": @(!was_showing)
	};

	RFClient* client = [[RFClient alloc] initWithPath:@"/bookmarks/settings"];
	[client postWithParams:params completion:^(UUHttpResponse* response) {
	}];

	[[NSNotificationCenter defaultCenter] postNotificationName:kRefreshBookmarksNotification object:self];
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(performFindPanelAction:)) {
		if ((item.tag == NSTextFinderActionShowFindInterface) && (self.selectedTimeline == kSelectionDiscover)) {
			return YES;
		}
		else if ((item.tag == NSTextFinderActionShowFindInterface) && (self.selectedTimeline == kSelectionPosts)) {
			return YES;
		}
		else if ((item.tag == NSTextFinderActionShowFindInterface) && (self.selectedTimeline == kSelectionPages)) {
			return YES;
		}
		else if ((item.tag == NSTextFinderActionShowFindInterface) && (self.selectedTimeline == kSelectionUploads)) {
			return YES;
		}
		else if ((item.tag == NSTextFinderActionShowFindInterface) && (self.selectedTimeline == kSelectionReplies)) {
			return YES;
		}
		else if ((item.tag == NSTextFinderActionShowFindInterface) && (self.selectedTimeline == kSelectionMovies)) {
			return YES;
		}
		else if ((item.tag == NSTextFinderActionShowFindInterface) && (self.selectedTimeline == kSelectionNotes)) {
			return YES;
		}
		else {
			return NO;
		}
	}
	else if (item.action == @selector(showPosts:)) {
		if (![RFSettings isUsingMicroblog]) {
			return NO;
		}
	}
	else if (item.action == @selector(showPages:)) {
		if (![RFSettings isUsingMicroblog]) {
			return NO;
		}
	}
	else if (item.action == @selector(showUploads:)) {
		if (![RFSettings isUsingMicroblog]) {
			return NO;
		}
	}
	else if (item.action == @selector(newCategory:)) {
		return [self canCreateNewCategory];
	}
	else if (item.action == @selector(reply:)) {
		if (self.selectedPostID.length == 0) {
			return NO;
		}
	}
	else if (item.action == @selector(goToProfile:)) {
		RFAccount* a = [RFSettings defaultAccount];
		if (a) {
			NSString* s = [NSString stringWithFormat:@"Go to @%@", a.username];
			[item setTitle:s];
		}
	}
	else if (item.action == @selector(toggleBookmarkSummaries:)) {
		if ([RFSettings boolForKey:kIsShowingBookmarkSummaries]) {
			[item setState:NSControlStateValueOn];
		}
		else {
			[item setState:NSControlStateValueOff];
		}

		if (self.selectedTimeline != kSelectionFavorites) {
			return NO;
		}
	}

	return YES;
}

- (void) performFindPanelAction:(id)sender
{
	if ([self.rootController respondsToSelector:@selector(showSearch:)]) {
		[self.rootController performSelector:@selector(showSearch:) withObject:nil];
	}
	else if ([self.rootController respondsToSelector:@selector(focusSearch)]) {
		[self.rootController performSelector:@selector(focusSearch)];
	}
}

- (IBAction) reply:(id)sender
{
	if (self.selectedPostID.length > 0) {
		NSString* url = [NSString stringWithFormat:@"microblog://reply/%@", self.selectedPostID];
		[[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:url]];
	}
}

#pragma mark -

- (void) checkPostsFromTimer:(NSTimer *)timer
{
	// only check for new posts if timeline selected
	NSMutableDictionary* args = [NSMutableDictionary dictionary];
	if (self.selectedTimeline == kSelectionTimeline) {
		NSString* top_post_id = [self topPostID];
		if (top_post_id.length > 0) {
			[args setObject:top_post_id forKey:@"since_id"];
		}
	}

	// always call to get publishing status, even if no new posts
	RFAccount* account = self.selectedAccount;
	RFClient* client = [[RFClient alloc] initWithPath:@"/posts/check"];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		NSInteger code = response.httpResponse.statusCode;
		NSDictionary* status = nil;
		if (code == 401 || code == 403) {
			status = @{};
		}
		else if (code == 200 && !response.httpError && [response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			status = [response.parsedResponse objectForKey:@"status"];
		}
		if ([status isKindOfClass:[NSDictionary class]]) {
			RFDispatchMainAsync(^{
				if (account == self.selectedAccount && [account.username isEqualToString:[RFSettings stringForKey:kAccountUsername]]) {
					[[NSNotificationCenter defaultCenter] postNotificationName:kPostStatusDidUpdateNotification object:self userInfo:status];
				}
			});
		}

		if ([response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			NSNumber* count = [response.parsedResponse objectForKey:@"count"];
			NSNumber* check_seconds = [response.parsedResponse objectForKey:@"check_seconds"];
			NSNumber* is_publishing = [response.parsedResponse objectForKey:@"is_publishing"];
			NSNumber* is_processing = [response.parsedResponse objectForKey:@"is_processing"];
			NSNumber* publishing_progress = [response.parsedResponse objectForKey:@"publishing_progress"];
			NSString* publishing_status = [response.parsedResponse objectForKey:@"publishing_status"];
			if (![publishing_progress isKindOfClass:[NSNumber class]]) {
				publishing_progress = nil;
			}
			if (![publishing_status isKindOfClass:[NSString class]]) {
				publishing_status = @"";
			}
			if (is_processing && [is_processing boolValue]) {
				RFDispatchMainAsync (^{
					[self showProcessingStatus];
				});
			}
			else if (is_publishing && [is_publishing boolValue]) {
				RFDispatchMainAsync (^{
					[self showPublishingStatus:publishing_status progress:publishing_progress];
				});
			}
			else if (count && count.integerValue > 0) {
				NSString* msg;
				if (count.integerValue == 1) {
					msg = @"1 new post";
				}
				else if (count.integerValue >= 40) {
					msg = @"40+ new posts";
				}
				else {
					msg = [NSString stringWithFormat:@"%@ new posts", count];
				}

				RFDispatchMainAsync (^{
					[self showMessageField:msg];
					[self hidePublishingStatus:YES];
				});
			}
			else {
				RFDispatchMainAsync (^{
					[self hideMessageField];
					[self hidePublishingStatus:YES];
				});
			}

			RFDispatchMainAsync (^{
				if ([check_seconds isKindOfClass:[NSNumber class]] && check_seconds.integerValue >= 1) {
					self.checkSeconds = check_seconds;
				}
				[self setupTimer];
			});
		}
	}];

	[self setupTimer];
}

- (void) closeOverlays
{
	[self hideHoveredLink];
	[self.window makeFirstResponder:nil];
	[self popToRootViewController];

	[self hideMessageField];
	[self hideCrosspostingBanner:nil];
	[self updateToolbarScrimVisibility];

	if (self.rootController) {
		WebView* closing_webview = [self currentWebView];
		if (closing_webview == self.signInWebView) {
			self.signInWebView = nil;
		}
		if (closing_webview == self.initialHybridWebView) {
			[self completeInitialHybridLoad];
		}

		[self.rootController.view removeFromSuperview];
		self.rootController = nil;
	}

	self.overlayLeftConstraint = nil;
	self.overlayRightConstraint = nil;
	self.overlayTopConstraint = nil;

	[self performClose:nil];
}

- (WebView *) currentWebView
{
	NSViewController* controller = [self.navigationStack peek];
	if ([controller isKindOfClass:[RFConversationController class]]) {
		RFConversationController* conversation_controller = (RFConversationController *)controller;
		return conversation_controller.webView;
	}
	else if ([controller isKindOfClass:[RFUserController class]]) {
		RFUserController* user_controller = (RFUserController *)controller;
		return user_controller.webView;
	}
	else if ([controller isKindOfClass:[RFFriendsController class]]) {
		RFFriendsController* friends_controller = (RFFriendsController *)controller;
		return friends_controller.webView;
	}
	else if ([controller isKindOfClass:[RFTopicController class]]) {
		RFTopicController* topic_controller = (RFTopicController *)controller;
		return topic_controller.webView;
	}
	else if ([controller isKindOfClass:[MBBookmarksController class]]) {
		MBBookmarksController* bookmarks_controller = (MBBookmarksController *)controller;
		return bookmarks_controller.showingBookmarks ? bookmarks_controller.webView : nil;
	}
	else if ([controller isKindOfClass:[MBSimpleTimelineController class]]) {
		MBSimpleTimelineController* simple_controller = (MBSimpleTimelineController *)controller;
		return simple_controller.webView;
	}
	else if ([controller isKindOfClass:[RFDiscoverController class]]) {
		RFDiscoverController* discover_controller = (RFDiscoverController *)controller;
		return discover_controller.webView;
	}
	else if ([self.rootController isKindOfClass:[MBBookmarksController class]]) {
		MBBookmarksController* bookmarks_controller = (MBBookmarksController *)self.rootController;
		return bookmarks_controller.showingBookmarks ? bookmarks_controller.webView : nil;
	}
	else if ([self.rootController isKindOfClass:[MBSimpleTimelineController class]]) {
		MBSimpleTimelineController* simple_controller = (MBSimpleTimelineController *)self.rootController;
		return simple_controller.webView;
	}
	else if ([self.rootController isKindOfClass:[RFDiscoverController class]]) {
		RFDiscoverController* discover_controller = (RFDiscoverController *)self.rootController;
		return discover_controller.webView;
	}
	else {
		return nil;
	}
}

- (NSView *) currentContainerView
{
	if ([self.navigationStack count] > 0) {
		NSViewController* controller = [self.navigationStack peek];
		return controller.view;
	}
	else if (self.rootController) {
		return self.rootController.view;
	}
	else {
		return self.timelineLayoutView;
	}
}

- (void) pushViewController:(NSViewController *)controller
{
	[self hideHoveredLink];
	if ([self.navigationStack count] == 0) {
		if (self.overlayLeftConstraint) {
			self.navigationLeftConstraint = self.overlayLeftConstraint;
			self.navigationRightConstraint = self.overlayRightConstraint;
		}
		else {
//			self.navigationLeftConstraint = self.timelineLeftConstraint;
//			self.navigationRightConstraint = self.timelineRightConstraint;
		}
		self.navigationLeftConstraint.constant = 0;
		self.navigationRightConstraint.constant = 0;
	}

	// restore fixed constraint
	if (self.navigationRightConstraint) {
		self.navigationRightConstraint.active = YES;
	}
	if (self.navigationPinnedConstraint) {
		self.navigationPinnedConstraint.active = NO;
	}

	WebView* current_webview = [self currentWebView];
	NSView* last_view = [self currentContainerView];
	[self pauseAudioInWebView:current_webview];
	[self.navigationStack push:controller];
	controller.view.translatesAutoresizingMaskIntoConstraints = NO;
	[self.containerView addSubview:controller.view positioned:NSWindowAbove relativeTo:last_view];

	[self addFixedConstraintsToView:controller.view containerView:last_view];
	[controller.view setNeedsLayout:YES];

	[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
		context.duration = 0.3;
		context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
		self.navigationLeftConstraint.animator.constant = [self.navigationStack count] * (-self.containerView.bounds.size.width);
		if (self.overlayLeftConstraint) {
			// constant is reversed here
			self.navigationRightConstraint.animator.constant = [self.navigationStack count] * (-self.containerView.bounds.size.width);
		}
		else {
			self.navigationRightConstraint.animator.constant = [self.navigationStack count] * self.containerView.bounds.size.width;
		}
	} completionHandler:^{
		// after animating, temporary pin to right
		self.navigationRightConstraint.active = NO;
		self.navigationPinnedConstraint.active = YES;

		// focus new controller
		[self.window makeFirstResponder:controller];
	}];
}

- (void) popViewController
{
	[self hideHoveredLink];
	if ([self.navigationStack count] == 0) {
		return;
	}

	WebView* current_webview = [self currentWebView];
	NSViewController* controller = [self.navigationStack pop];
	if (controller) {
		[self pauseAudioInWebView:current_webview];

		// restore fixed constraint
		self.navigationRightConstraint.active = YES;
		self.navigationPinnedConstraint.active = NO;

		[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
			context.duration = 0.3;
			context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];

			self.navigationLeftConstraint.animator.constant = [self.navigationStack count] * (-self.containerView.bounds.size.width);
			self.navigationRightConstraint.animator.constant = [self.navigationStack count] * (-self.containerView.bounds.size.width);
		} completionHandler:^{
			[controller.view removeFromSuperview];

			// focus old controller
			NSViewController* controller = [self.navigationStack peek];
			if (controller) {
				[self.window makeFirstResponder:controller];
			}
			else {
				[self.window makeFirstResponder:self.rootController];
				if ([self.rootController isKindOfClass:[MBBookmarksController class]]) {
					[(MBBookmarksController *)self.rootController focusContent];
				}
			}
		}];
	}
}

- (void) popToRootViewController
{
	while ([self.navigationStack peek] != nil) {
		[self popViewController];
	}
}

- (void) addFixedConstraintsToView:(NSView *)addingView containerView:(NSView *)lastView
{
	NSLayoutConstraint* left_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeLeading relatedBy:NSLayoutRelationEqual toItem:lastView attribute:NSLayoutAttributeTrailing multiplier:1.0 constant:0.0];
	left_constraint.priority = NSLayoutPriorityDefaultHigh;
	left_constraint.active = YES;

	NSLayoutConstraint* right_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeLeading relatedBy:NSLayoutRelationEqual toItem:self.containerView attribute:NSLayoutAttributeLeading multiplier:1.0 constant:0.0];
	right_constraint.priority = NSLayoutPriorityDefaultHigh;
	right_constraint.active = NO;
	self.navigationPinnedConstraint = right_constraint;

	NSLayoutConstraint* top_constraint = [addingView.topAnchor constraintEqualToAnchor:self.contentWrapperView.safeAreaLayoutGuide.topAnchor];
	top_constraint.priority = NSLayoutPriorityDefaultHigh;
	top_constraint.active = YES;

	NSLayoutConstraint* bottom_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeBottom relatedBy:NSLayoutRelationEqual toItem:lastView attribute:NSLayoutAttributeBottom multiplier:1.0 constant:0.0];
	bottom_constraint.priority = NSLayoutPriorityDefaultHigh;
	bottom_constraint.active = YES;

	NSLayoutConstraint* width_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeWidth relatedBy:NSLayoutRelationEqual toItem:self.containerView attribute:NSLayoutAttributeWidth multiplier:1.0 constant:0.0];
	width_constraint.priority = NSLayoutPriorityDefaultHigh;
	width_constraint.active = YES;

//	NSLayoutConstraint* width_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeWidth relatedBy:NSLayoutRelationEqual toItem:nil attribute:NSLayoutAttributeNotAnAttribute multiplier:1.0 constant:self.containerView.bounds.size.width];
//	width_constraint.priority = NSLayoutPriorityDefaultHigh;
//	width_constraint.active = YES;
}

- (void) addResizeConstraintsToOverlay:(NSView *)addingView containerView:(NSView *)lastView
{
	NSLayoutConstraint* left_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeLeading relatedBy:NSLayoutRelationEqual toItem:lastView attribute:NSLayoutAttributeLeading multiplier:1.0 constant:0.0];
	left_constraint.priority = NSLayoutPriorityDefaultHigh;
	left_constraint.active = YES;

	self.overlayLeftConstraint = left_constraint;

	NSLayoutConstraint* right_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeTrailing relatedBy:NSLayoutRelationEqual toItem:lastView attribute:NSLayoutAttributeTrailing multiplier:1.0 constant:0.0];
	right_constraint.priority = NSLayoutPriorityDefaultHigh;
	right_constraint.active = YES;

	self.overlayRightConstraint = right_constraint;

	NSLayoutConstraint* top_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeTop relatedBy:NSLayoutRelationEqual toItem:lastView attribute:NSLayoutAttributeTop multiplier:1.0 constant:0.0];
	if ((lastView == self.containerView) && ![self shouldExtendContentUnderToolbar]) {
		top_constraint = [addingView.topAnchor constraintEqualToAnchor:self.contentWrapperView.safeAreaLayoutGuide.topAnchor];
	}
	self.overlayTopConstraint = top_constraint;
	top_constraint.priority = NSLayoutPriorityDefaultHigh;
	top_constraint.active = YES;

	NSLayoutConstraint* bottom_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeBottom relatedBy:NSLayoutRelationEqual toItem:lastView attribute:NSLayoutAttributeBottom multiplier:1.0 constant:0.0];
	bottom_constraint.priority = NSLayoutPriorityDefaultHigh;
	bottom_constraint.active = YES;

//	NSLayoutConstraint* width_constraint = [NSLayoutConstraint constraintWithItem:addingView attribute:NSLayoutAttributeWidth relatedBy:NSLayoutRelationEqual toItem:nil attribute:NSLayoutAttributeNotAnAttribute multiplier:1.0 constant:self.containerView.bounds.size.width];
//	width_constraint.priority = NSLayoutPriorityDefaultHigh;
//	width_constraint.active = YES;
}

- (void) showRootController:(NSViewController *)controller
{
	[self hideHoveredLink];
	self.rootController = controller;

	NSRect r = self.timelineLayoutView.bounds;
	self.rootController.view.frame = r;
	self.rootController.view.alphaValue = 0.0;

	self.rootController.view.translatesAutoresizingMaskIntoConstraints = NO;
	[self.containerView addSubview:self.rootController.view positioned:NSWindowAbove relativeTo:self.timelineLayoutView];

	self.rootController.view.animator.alphaValue = 1.0;
	[self addResizeConstraintsToOverlay:self.rootController.view containerView:self.containerView];
	[self updateToolbarScrimVisibility];

	RFDispatchMainAsync(^{
		if (self.rootController != controller || controller.view.window != self.window) {
			return;
		}
		// Actions such as New Note may have already focused an editor in this pane.
		NSResponder* responder = self.window.firstResponder;
		if ([responder isKindOfClass:[NSView class]] && [(NSView *)responder isDescendantOf:controller.view]) {
			return;
		}
		[self.window makeFirstResponder:controller];
		if ([controller isKindOfClass:[MBBookmarksController class]]) {
			[(MBBookmarksController *)controller focusContent];
		}
	});
}

- (void) showTopicsWithSearch:(NSString *)term
{
	RFTopicController* controller = [[RFTopicController alloc] initWithTopic:term];
	[controller view];
	[self setupWebDelegates:controller.webView];

	[self pushViewController:controller];
}

- (void) showHighlights
{
	if (![self.rootController isKindOfClass:[MBBookmarksController class]]) {
		[self showFavorites:nil];
	}
	[(MBBookmarksController *)self.rootController showHighlights];
}

- (void) showConversationWithPostID:(NSString *)postID
{
	// select and remember webview for unselection
	WebView* current_webview = [self currentWebView];
	NSView* current_container = [self currentContainerView];
	BOOL can_press_post = (current_webview == current_container) || [current_webview isDescendantOf:current_container];
	if (can_press_post) {
		[self setPressed:YES withPostID:postID];
	}

	RFConversationController* controller = [[RFConversationController alloc] initWithPostID:postID];
	[controller view];
	[self setupWebDelegates:controller.webView];

	if (can_press_post) {
		// give the selection a moment to be visible before animating away
		RFDispatchSeconds (0.1, ^{
			[self pushViewController:controller];
		});

		// unselect after delay
		NSString* js = [NSString stringWithFormat:@"document.getElementById('post_%@')?.classList.remove('is_pressed');", postID];
		RFDispatchSeconds (0.5, ^{
			[current_webview stringByEvaluatingJavaScriptFromString:js];
		});
	}
	else {
		[self pushViewController:controller];
	}
}

- (void) showShareWithPostID:(NSString *)postID
{
	NSString* link = [self linkOfPostID:postID];
	NSURL* url = [NSURL URLWithString:link];

	[[NSWorkspace sharedWorkspace] openURL:url];

//	NSArray* items = @[ [NSURL URLWithString:@"https://manton.org/"] ];
//	NSSharingServicePicker* picker = [[NSSharingServicePicker alloc] initWithItems:items];
//	picker.delegate = self;
//
//	NSRect r = [self rectOfPostID:postID];
//	[picker showRelativeToRect:r ofView:[self currentWebView] preferredEdge:NSRectEdgeMinY];
}

- (void) showProfileWithUsername:(NSString *)username
{
	if (self.selectedTimeline >= kSelectionPosts) {
		[self showTimeline:nil];
	}

	// check username cache first, then check server
	if ([self.cachedUsernames containsObject:username]) {
		// navigate to profile
		[self showProfileWithExistingUsername:username];
	}
	else {
		[self checkUsername:username completion:^(BOOL exists) {
			if (exists) {
				// cache our answer
				[self.cachedUsernames addObject:username];

				// navigate to profile
				[self showProfileWithExistingUsername:username];
			}
			else {
				// no username, so visit that path on the web
				NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"https://micro.blog/%@", username]];
				[[NSWorkspace sharedWorkspace] openURL:url];
			}
		}];
	}
}

- (void) showProfileWithExistingUsername:(NSString *)username
{
	RFUserController* controller = [[RFUserController alloc] initWithUsername:username];
	[controller view];
	[self setupWebDelegates:controller.webView];

	[self pushViewController:controller];
}

- (void) checkUsername:(NSString *)username completion:(void (^)(BOOL exists))handler
{
	// get the JSON Feed for the user, will be 404 if no username exists
	RFClient* client = [[RFClient alloc] initWithFormat:@"/posts/%@?count=0", [username mb_usernamePathComponent]];
	[client getWithCompletion:^(UUHttpResponse* response) {
		BOOL found_user = NO;
		if (response.httpError == nil) {
			found_user = YES;
		}
		RFDispatchMain(^{
			handler(found_user);
		});
	}];
}

- (void) updateCachedUsers
{
	NSArray* usernames = [self usernamesInCurrentView];
	[self.cachedUsernames addObjectsFromArray:usernames];
}

- (void) selectSidebarRow:(NSInteger)sidebarRow
{
	for (NSInteger row = 0; row < self.sidebarItems.count; row++) {
		NSInteger sidebar_row = [[self.sidebarItems objectAtIndex:row] integerValue];
		if (sidebar_row == sidebarRow) {
			[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
			break;
		}
	}

	[self updateToolbarForSidebarSelection];
}

- (void) startLoadingSidebarRow:(NSInteger)sidebarRow
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kTimelineDidStartLoading object:self userInfo:@{
		kTimelineSidebarRowKey: @(sidebarRow)
	}];
}

- (void) stopLoadingSidebarRow
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kTimelineDidStopLoading object:self userInfo:@{}];
}

#pragma mark -

- (void) showNotificationWithTitle:(NSString *)title text:(NSString *)text
{
	NSUserNotification* notification = [[NSUserNotification alloc] init];
	notification.title = title;
	notification.informativeText = text;
	[[NSUserNotificationCenter defaultUserNotificationCenter] deliverNotification:notification];
}

- (void) userNotificationCenter:(NSUserNotificationCenter *)center didActivateNotification:(NSUserNotification *)notification
{
	[self showMentions:nil];
}

- (NSArray<NSSharingService *> *)sharingServicePicker:(NSSharingServicePicker *)sharingServicePicker sharingServicesForItems:(NSArray *)items proposedSharingServices:(NSArray<NSSharingService *> *)proposedServices
{
	NSURL* item = [items objectAtIndex:0];
	NSURL* app_url = [[NSWorkspace sharedWorkspace] URLForApplicationToOpenURL:item];
	NSImage* browser_img = [[NSWorkspace sharedWorkspace] iconForFile:app_url.path];

	NSMutableArray* services = [proposedServices mutableCopy];
	NSSharingService* browser_service = [[NSSharingService alloc] initWithTitle:@"Open in Browser" image:browser_img alternateImage:nil handler:^{
		[[NSWorkspace sharedWorkspace] openURL:item];
	}];
	[services insertObject:browser_service atIndex:0];

	return services;
}

#pragma mark -

- (NSString *) topPostID
{
	// class: "post post_1234"
	NSString* js = @"document.querySelector('.post')?.id.split('_')[1] || ''";
	NSString* post_id = [[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
	return post_id;
}

- (NSString *) findSelectedPostID
{
	// get selection ignoring current selected post ID
	NSString* js = [NSString stringWithFormat:@"var divs = document.querySelectorAll('div.post.is_selected');"
		"if (divs.length > 0) {"
		"	var result = Array.from(divs).find(post => post.id !== 'post_%@');"
		"	if (result == null) {"
		"		'%@';"
		"	}"
		"	else {"
		"		result.id.split('_')[1];"
		"	}"
		"}"
		"else {"
		"	'%@';"
		"}", self.selectedPostID, self.selectedPostID, self.selectedPostID];
	NSString* post_id = [[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
	return post_id;
}

- (void) setSelected:(BOOL)isSelected withPostID:(NSString *)postID
{
	NSString* js;
	if (isSelected) {
		js = [NSString stringWithFormat:@"document.getElementById('post_%@')?.classList.add('is_selected');", postID];
	}
	else {
		js = [NSString stringWithFormat:@"document.getElementById('post_%@')?.classList.remove('is_selected');", postID];
	}
	[[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
}

- (void) setPressed:(BOOL)isPressed withPostID:(NSString *)postID
{
	NSString* js;
	if (isPressed) {
		js = [NSString stringWithFormat:@"document.getElementById('post_%@')?.classList.add('is_pressed');", postID];
	}
	else {
		js = [NSString stringWithFormat:@"document.getElementById('post_%@')?.classList.remove('is_pressed');", postID];
	}
	[[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
}

- (void) updateSelectionFromMove
{
	self.selectedPostID = [self findSelectedPostID];
	NSString* js = [NSString stringWithFormat:@"document.getElementById('post_%@').scrollIntoView({ behavior: 'smooth', block: 'nearest' });", self.selectedPostID];
	[[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
}

- (NSString *) usernameOfPostID:(NSString *)postID
{
	NSString* username_js = [NSString stringWithFormat:@"document.querySelector('#post_%@ .post_username')?.textContent || '';", postID];
	NSString* username_s = [[self currentWebView] stringByEvaluatingJavaScriptFromString:username_js];
	return [username_s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (NSArray *) usernamesInCurrentView
{
	NSString* js = @"Array.from(document.querySelectorAll('.post_username'))\
		.map(e => e.textContent.trim())\
		.filter(u => u.length > 0)\
		.join(',');";

	NSString* usernames_s = [[self currentWebView] stringByEvaluatingJavaScriptFromString:js];
	NSArray* usernames = [usernames_s componentsSeparatedByString:@","];
	return usernames;
}

- (NSString *) linkOfPostID:(NSString *)postID
{
	NSString* username_js = [NSString stringWithFormat:@"document.querySelector('#post_%@ .post_link')?.textContent || '';", postID];
	NSString* username_s = [[self currentWebView] stringByEvaluatingJavaScriptFromString:username_js];
	return [username_s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (void) showURL:(NSURL *)url
{
	BOOL found_microblog_url = NO;

	NSString* hostname = [url host];
	if ([hostname isEqualToString:@"micro.blog"]) {
		NSString* path = [NSString mb_trimmedPathForURL:url];
		NSArray* pieces = [path componentsSeparatedByString:@"/"];
		if ([path hasPrefix:@"account/"]) {
			// e.g. /account/logs
			found_microblog_url = NO;
		}
		else if ((pieces.count == 2) && [[pieces firstObject] isEqualToString:@"discover"]) {
			// e.g. /discover/books
			found_microblog_url = YES;
			[self showTopicsWithSearch:[pieces lastObject]];
		}
		else if ([[pieces firstObject] isEqualToString:@"about"]) {
			// e.g. /about/api
			found_microblog_url = NO;
		}
		else if ([[pieces firstObject] isEqualToString:@"books"]) {
			// e.g. /books/12345
			found_microblog_url = NO;
		}
		else if ([[pieces firstObject] isEqualToString:@"bookmarks"]) {
			// e.g. /bookmarks/12345
			found_microblog_url = NO;
		}
		else if ([[pieces firstObject] isEqualToString:@"discover"]) {
			// e.g. /discover
			found_microblog_url = YES;
			[self showDiscover:nil];
		}
		else if (path.length > 0 && (pieces.count == 1 || [path mb_isAuthorUsername])) {
			found_microblog_url = YES;
			[self showProfileWithUsername:path];
		}
		else if ((pieces.count == 2 || [path.stringByDeletingLastPathComponent mb_isAuthorUsername]) &&
				 [pieces.lastObject rangeOfString:@"^[0-9]+$" options:NSRegularExpressionSearch].location != NSNotFound) {
			found_microblog_url = YES;
			[self showConversationWithPostID:pieces.lastObject];
		}
	}

	if (!found_microblog_url) {
		if ([url.pathExtension isEqualToString:@"jpg"] || [url.pathExtension isEqualToString:@"png"]) {
			[[NSNotificationCenter defaultCenter] postNotificationName:kOpenPhotoURLNotification object:self userInfo:@{ kOpenPhotoURLKey: url }];
		}
		else {
			[[NSWorkspace sharedWorkspace] openURL:url];
		}
	}
}

- (void) setStatusDetail:(NSString *)status
{
	BOOL has_detail = (status.length > 0);
	self.statusDetailTextField.stringValue = status;
	self.statusDetailTextField.hidden = !has_detail;
	if (has_detail) {
		self.statusProgressCompactTopConstraint.active = NO;
		self.statusProgressDetailTopConstraint.active = YES;
		self.statusBubbleHeightConstraint.constant = 86;
	}
	else {
		self.statusProgressDetailTopConstraint.active = NO;
		self.statusProgressCompactTopConstraint.active = YES;
		self.statusBubbleHeightConstraint.constant = 62;
	}
}

- (void) showPublishingStatus:(NSString *)status progress:(NSNumber *)progress
{
	MBStatusBubbleView* bubble = [[self.statusBubble subviews] firstObject];
	[bubble setProcessing:NO];
	[bubble setWindowActive:self.window.isKeyWindow];

	[self setStatusDetail:status];
	self.statusProgressIndicator.indeterminate = NO;
	[self.statusProgressIndicator stopAnimation:nil];
	double progress_value = MIN (MAX (progress.doubleValue, 0.0), 1.0);
	self.statusProgressIndicator.doubleValue = progress_value;
	self.statusBubble.hidden = NO;
	self.statusBubble.animator.alphaValue = 1.0;
}

- (void) showProcessingStatus
{
	MBStatusBubbleView* bubble = [[self.statusBubble subviews] firstObject];
	[bubble setProcessing:YES];
	[bubble setWindowActive:self.window.isKeyWindow];

	[self setStatusDetail:@""];
	self.statusProgressIndicator.indeterminate = YES;
	[self.statusProgressIndicator startAnimation:nil];
	self.statusBubble.hidden = NO;
	self.statusBubble.animator.alphaValue = 1.0;
}

- (void) hidePublishingStatus:(BOOL)animate
{
	[self.statusProgressIndicator stopAnimation:nil];
	if (animate) {
		[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
			context.duration = 0.2;
			self.statusBubble.animator.alphaValue = 0.0;
		} completionHandler:^{
			if (self.statusBubble.alphaValue == 0.0) {
				self.statusBubble.hidden = YES;
			}
		}];
	}
	else {
		self.statusBubble.alphaValue = 0.0;
		self.statusBubble.hidden = YES;
	}
}

- (void) updateCrosspostingBanner
{
	if (self.selectedTimeline != kSelectionTimeline || !self.rootController || ![RFSettings boolForKey:kIsCrosspostingReset]) {
		[self hideCrosspostingBanner:nil];
		return;
	}
	if (self.crosspostingBanner) {
		return;
	}

	MBMessageBox* banner = [[MBMessageBox alloc] initWithFrame:NSZeroRect];
	banner.translatesAutoresizingMaskIntoConstraints = NO;
	banner.boxType = NSBoxCustom;
	banner.titlePosition = NSNoTitle;
	banner.contentViewMargins = NSZeroSize;
	self.crosspostingBanner = banner;
	[self.containerView addSubview:banner positioned:NSWindowAbove relativeTo:self.rootController.view];

	NSTextField* message = [NSTextField wrappingLabelWithString:@"Cross-posting has been reset and will need to be reauthorized."];
	message.translatesAutoresizingMaskIntoConstraints = NO;
	message.textColor = [NSColor colorNamed:@"color_notification_text"];
	[banner.contentView addSubview:message];

	NSButton* button = [NSButton buttonWithTitle:@"Show Cross-posting" target:self action:@selector(showCrossposting:)];
	button.translatesAutoresizingMaskIntoConstraints = NO;
	[button setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
	[banner.contentView addSubview:button];

	// Keep the banner below both the toolbar and the optional new-posts notice.
	NSView* timeline = self.rootController.view;
	NSLayoutYAxisAnchor* safe_top = self.contentWrapperView.safeAreaLayoutGuide.topAnchor;
	NSLayoutConstraint* preferred_top = [banner.topAnchor constraintEqualToAnchor:safe_top];
	preferred_top.priority = NSLayoutPriorityDefaultLow;
	self.overlayTopConstraint.active = NO;
	[NSLayoutConstraint activateConstraints:@[
		[banner.leadingAnchor constraintEqualToAnchor:timeline.leadingAnchor],
		[banner.trailingAnchor constraintEqualToAnchor:timeline.trailingAnchor],
		[banner.topAnchor constraintGreaterThanOrEqualToAnchor:safe_top],
		[banner.topAnchor constraintGreaterThanOrEqualToAnchor:self.timelineLayoutView.topAnchor],
		preferred_top,
		[banner.bottomAnchor constraintEqualToAnchor:timeline.topAnchor],
		[message.leadingAnchor constraintEqualToAnchor:banner.leadingAnchor constant:16],
		[message.trailingAnchor constraintEqualToAnchor:button.leadingAnchor constant:-12],
		[message.topAnchor constraintEqualToAnchor:banner.topAnchor constant:12],
		[message.bottomAnchor constraintEqualToAnchor:banner.bottomAnchor constant:-12],
		[button.trailingAnchor constraintEqualToAnchor:banner.trailingAnchor constant:-16],
		[button.centerYAnchor constraintEqualToAnchor:banner.centerYAnchor]
	]];
}

- (void) hideCrosspostingBanner:(id)sender
{
	[self.crosspostingBanner removeFromSuperview];
	self.crosspostingBanner = nil;
	self.overlayTopConstraint.active = YES;
}

- (void) showCrossposting:(id)sender
{
	[[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://micro.blog/account/crossposting"]];
}

- (void) showMessageField:(NSString *)message
{
	if (self.selectedTimeline == kSelectionTimeline) {
		self.messageField.stringValue = message;
		self.messageBox.hidden = NO;
		self.messageTopConstraint.animator.constant = -1;
	}
}

- (void) hideMessageField
{
	self.messageTopConstraint.animator.constant = -35;
	self.messageBox.hidden = YES;
	[self.messageSpinner stopAnimation:nil];
}

- (BOOL) isSelectedFavorites
{
	return (self.selectedTimeline == kSelectionFavorites);
}

- (void) updateToolbarForSidebarSelection
{
	NSToolbar* toolbar = self.window.toolbar;
	NSArray* contextual_items = @[ @"UploadButton", @"RecordAudioNote", @"NewNote" ];
	NSArray* desired_items = @[];
	if (self.selectedTimeline == kSelectionUploads) {
		desired_items = @[ @"UploadButton" ];
	}
	else if (self.selectedTimeline == kSelectionNotes) {
		desired_items = [RFSettings boolForKey:kIsUsingAI] ? @[ @"RecordAudioNote", @"NewNote" ] : @[ @"NewNote" ];
	}
	for (NSInteger i = toolbar.items.count - 1; i >= 0; i--) {
		NSString* identifier = toolbar.items[i].itemIdentifier;
		if ([contextual_items containsObject:identifier] && ![desired_items containsObject:identifier]) {
			[toolbar removeItemAtIndex:i];
		}
	}
	for (NSString* identifier in desired_items) {
		BOOL exists = NO;
		NSInteger insert_index = toolbar.items.count;
		for (NSInteger i = 0; i < toolbar.items.count; i++) {
			NSString* existing_id = toolbar.items[i].itemIdentifier;
			exists |= [existing_id isEqualToString:identifier];
			if ([existing_id isEqualToString:@"NewPost"] || ([identifier isEqualToString:@"RecordAudioNote"] && [existing_id isEqualToString:@"NewNote"])) {
				insert_index = i;
				break;
			}
		}
		if (!exists) {
			[toolbar insertItemWithItemIdentifier:identifier atIndex:insert_index];
		}
	}
}

- (void) recordAudioNote:(id)sender
{
	[self.notesController recordAudioNote];
}

#pragma mark -

- (void) completeInitialHybridLoad
{
	if (self.hasCompletedInitialHybridLoad) {
		return;
	}
	self.hasCompletedInitialHybridLoad = YES;
	self.initialHybridWebView = nil;

	// Logs may have already scheduled a check while the timeline was loading.
	if (!self.checkTimer.isValid) {
		[self setupTimer];
	}
	[[NSNotificationCenter defaultCenter] postNotificationName:kInitialHybridLoadDidCompleteNotification object:self];
}

#pragma mark -

- (void) hideHoveredLink
{
	self.linkHoverBubble.hidden = YES;
	self.linkHoverBubble.textField.stringValue = @"";
	if (self.linkHoverTrackingArea) {
		[self.hoveredWebView removeTrackingArea:self.linkHoverTrackingArea];
		self.linkHoverTrackingArea = nil;
	}
	self.hoveredWebView = nil;
}

- (void) mouseExited:(NSEvent *)event
{
	if (event.trackingArea == self.linkHoverTrackingArea) {
		[self hideHoveredLink];
	}
}

- (void) webView:(WebView *)sender mouseDidMoveOverElement:(NSDictionary *)elementInformation modifierFlags:(NSUInteger)modifierFlags
{
	if (sender != [self currentWebView]) {
		return;
	}
	NSURL* url = elementInformation[WebElementLinkURLKey];
	// Check the raw href; WebElementLinkURLKey resolves "#" to the page URL.
	DOMNode* node = elementInformation[WebElementDOMNodeKey];
	while (node) {
		if ([node isKindOfClass:[DOMElement class]] && [node.nodeName caseInsensitiveCompare:@"a"] == NSOrderedSame) {
			if ([[(DOMElement *)node getAttribute:@"href"] isEqualToString:@"#"]) {
				[self hideHoveredLink];
				return;
			}
			break;
		}
		node = node.parentNode;
	}
	if (url.absoluteString.length == 0 || !self.window.isKeyWindow) {
		[self hideHoveredLink];
		return;
	}
	if (self.hoveredWebView != sender) {
		[self hideHoveredLink];
		self.hoveredWebView = sender;
		self.linkHoverTrackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect | NSTrackingAssumeInside owner:self userInfo:nil];
		[sender addTrackingArea:self.linkHoverTrackingArea];
	}
	self.linkHoverBubble.textField.stringValue = url.absoluteString;
	self.linkHoverBubble.hidden = NO;
}

- (void) webView:(WebView *)sender didStartProvisionalLoadForFrame:(WebFrame *)frame
{
	if (sender == [self currentWebView] && frame == sender.mainFrame) {
		[self hideHoveredLink];
	}
}

- (void) showSignInRequiredInFrame:(WebFrame *)frame
{
	NSString* html = @"<!doctype html><html lang='en'><meta charset='utf-8'>"
		"<meta name='color-scheme' content='light dark'>"
		"<style>"
		"body { margin: 0; min-height: 100vh; display: grid; place-items: center; font: 13px/1.5 -apple-system, sans-serif; text-align: center; }"
		"main { max-width: 300px; padding: 24px; }"
		"h1 { margin: 0; font-size: 19px; font-weight: 600; }"
		"p { margin: 6px 0 18px; color: -apple-system-secondary-label; }"
		"a { display: inline-block; padding: 5px 16px; border-radius: 8px; background: #06c; color: white; text-decoration: none; font-weight: 500; }"
		"a:active { filter: brightness(0.85); }"
		"</style><body><main class='container'>"
		"<h1>Sign-in required</h1>"
		"<p>This session no longer has access. To reconnect, sign in with the same Micro.blog account in your browser.</p>"
		"<a href='https://micro.blog/account/mac'>Sign In Again</a>"
		"</main></body></html>";
	[frame loadHTMLString:html baseURL:nil];
}

- (void) webView:(WebView *)webView didCommitLoadForFrame:(WebFrame *)frame
{
	if (frame != webView.mainFrame) {
		return;
	}

	NSURLResponse* response = frame.dataSource.response;
	if (![response isKindOfClass:[NSHTTPURLResponse class]]) {
		return;
	}
	NSHTTPURLResponse* http_response = (NSHTTPURLResponse *)response;
	NSInteger status_code = http_response.statusCode;
	if (![http_response.URL.host isEqualToString:@"micro.blog"]) {
		return;
	}

	BOOL needs_sign_in = (status_code == 401 || status_code == 403) && [http_response.URL.path hasPrefix:@"/hybrid/"];
	if (!needs_sign_in && status_code != 500) {
		return;
	}

	if (webView == self.signInWebView) {
		self.signInWebView = nil;
	}
	[self completeInitialHybridLoad];

	if (needs_sign_in) {
		if (webView == [self currentWebView]) {
			self.shouldSignInForTimeline = YES;
		}
		[self showSignInRequiredInFrame:frame];
		return;
	}

	[frame loadHTMLString:@"" baseURL:nil];
	if (webView != [self currentWebView]) {
		return;
	}

	NSString* msg = [NSString stringWithFormat:@"If the error continues, try restarting Micro.blog or choosing File → Sign Out. (HTTP code: %ld)", (long)status_code];

	NSAlert* alert = [[NSAlert alloc] init];
	[alert addButtonWithTitle:@"OK"];
	[alert setMessageText:@"Error loading Micro.blog timeline"];
	[alert setInformativeText:msg];
	[alert beginSheetModalForWindow:self.window completionHandler:nil];
}

- (void) webView:(WebView *)webView didFinishLoadForFrame:(WebFrame *)frame
{
	if (frame != webView.mainFrame) {
		return;
	}

	NSScrollView* scrollview = webView.mainFrame.frameView.documentView.enclosingScrollView;
	[scrollview setVerticalScrollElasticity:NSScrollElasticityAllowed];
	[scrollview setHorizontalScrollElasticity:NSScrollElasticityNone];

	[self setupCSS:webView];

	NSURLResponse* loaded_response = frame.dataSource.response;
	NSURL* loaded_url = loaded_response.URL;
	if (loaded_url == nil) {
		loaded_url = frame.dataSource.request.URL;
	}
	if ([loaded_url.host isEqualToString:@"micro.blog"] && [loaded_url.path hasPrefix:@"/hybrid/"]) {
		BOOL is_successful_response = YES;
		if ([loaded_response isKindOfClass:[NSHTTPURLResponse class]]) {
			NSInteger status_code = [(NSHTTPURLResponse *)loaded_response statusCode];
			is_successful_response = (status_code >= 200) && (status_code < 300);
		}

		// A successful sign-in redirects to the requested hybrid page.
		if ((webView == self.signInWebView) && is_successful_response && ![loaded_url.path isEqualToString:@"/hybrid/signin"]) {
			self.shouldSignInForTimeline = NO;
			self.signInWebView = nil;
		}
		[self completeInitialHybridLoad];
	}

	// The bookmarks page may finish loading after switching to a native tab.
	if ([self.rootController isKindOfClass:[MBBookmarksController class]] && webView == [(MBBookmarksController *)self.rootController webView]) {
		[(MBBookmarksController *)self.rootController bookmarksDidFinishLoading];
		[self updateCachedUsers];
		return;
	}
	if (webView != [self currentWebView]) {
		return;
	}

	[self stopLoadingSidebarRow];
	[self updateCachedUsers];
}

- (void) showWebViewError:(NSError *)error webView:(WebView *)webView frame:(WebFrame *)frame
{
	if (frame != webView.mainFrame) {
		return;
	}

	if ([error.domain isEqualToString:NSURLErrorDomain] && (error.code == NSURLErrorCancelled)) {
		if (webView == self.initialHybridWebView) {
			[self completeInitialHybridLoad];
		}
		return;
	}

	if ([error.domain isEqualToString:WebKitErrorDomain] && (error.code == WebKitErrorFrameLoadInterruptedByPolicyChange)) {
		return;
	}

	NSURL* failing_url = [error.userInfo objectForKey:NSURLErrorFailingURLErrorKey];
	if (![failing_url isKindOfClass:[NSURL class]]) {
		failing_url = frame.provisionalDataSource.request.URL;
	}
	if (failing_url == nil) {
		failing_url = frame.dataSource.request.URL;
	}

	if (![failing_url.host isEqualToString:@"micro.blog"] || ![failing_url.path hasPrefix:@"/hybrid/"]) {
		return;
	}

	if (webView == self.signInWebView) {
		self.signInWebView = nil;
	}
	[self completeInitialHybridLoad];

	// The bookmarks page may finish loading after switching to a native tab.
	if ([self.rootController isKindOfClass:[MBBookmarksController class]] && webView == [(MBBookmarksController *)self.rootController webView]) {
		[(MBBookmarksController *)self.rootController bookmarksDidFinishLoading];
	}
	if (webView != [self currentWebView]) {
		return;
	}

	if (![self.rootController isKindOfClass:[MBBookmarksController class]]) {
		[self stopLoadingSidebarRow];
	}

	NSAlert* alert = [[NSAlert alloc] init];
	[alert addButtonWithTitle:@"OK"];
	[alert setMessageText:@"Error Loading Micro.blog"];
	[alert setInformativeText:[error mb_networkMessageWithResponse:nil]];
	[alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse returnCode) {
	}];
}

- (void) webView:(WebView *)webView didFailProvisionalLoadWithError:(NSError *)error forFrame:(WebFrame *)frame
{
	[self showWebViewError:error webView:webView frame:frame];
}

- (void) webView:(WebView *)webView didFailLoadWithError:(NSError *)error forFrame:(WebFrame *)frame
{
	[self showWebViewError:error webView:webView frame:frame];
}

- (void) webView:(WebView *)webView decidePolicyForNavigationAction:(NSDictionary *)actionInformation request:(NSURLRequest *)request frame:(WebFrame *)frame decisionListener:(id<WebPolicyDecisionListener>)listener
{
	if ([[actionInformation objectForKey:WebActionNavigationTypeKey] integerValue] == WebNavigationTypeLinkClicked) {
		if (![self openBookmarkURL:request.URL webView:webView]) {
			[self showURL:request.URL];
		}
		[listener ignore];
	}
	else if ([request.URL.scheme isEqualToString:@"microblog"]) {
		[[NSNotificationCenter defaultCenter] postNotificationName:kOpenMicroblogURLNotification object:self userInfo:@{ kOpenMicroblogURLKey: request.URL }];
		[listener ignore];
	}
	else {
		[listener use];
	}
}

- (BOOL) openBookmarkURL:(NSURL *)url webView:(WebView *)webView
{
	if ([self.rootController isKindOfClass:[MBBookmarksController class]]) {
		MBBookmarksController* controller = (MBBookmarksController *)self.rootController;
		if (controller.showingBookmarks && webView == controller.webView) {
			NSString* bookmark_id = [MBReaderController bookmarkIDForURL:url];
			if (bookmark_id) {
				if (kReaderWindowEnabled) {
					[MBReaderController showReaderWithBookmarkID:bookmark_id];
				}
				else {
					[[NSWorkspace sharedWorkspace] openURL:url];
				}
				return YES;
			}
		}
	}
	return NO;
}

- (void) webView:(WebView *)webView decidePolicyForNewWindowAction:(NSDictionary *)actionInformation request:(NSURLRequest *)request newFrameName:(NSString *)frameName decisionListener:(id<WebPolicyDecisionListener>)listener
{
	if ([self openBookmarkURL:request.URL webView:webView]) {
		[listener ignore];
	}
	else {
		[listener use];
	}
}

- (void) webView:(WebView *)sender resource:(id)identifier didFailLoadingWithError:(NSError *)error fromDataSource:(WebDataSource *)dataSource
{
	NSLog (@"WebView did fail: %@", error);
}

- (NSArray *) webView:(WebView *)sender contextMenuItemsForElement:(NSDictionary *)element defaultMenuItems:(NSArray *)defaultMenuItems
{
	NSMutableArray* new_items = [NSMutableArray array];

	for (NSMenuItem* item in defaultMenuItems) {
		switch (item.tag) {
			case 2000: // Open Link
			case WebMenuItemTagOpenLinkInNewWindow:
			case WebMenuItemTagDownloadLinkToDisk:
			case WebMenuItemTagOpenImageInNewWindow:
			case WebMenuItemTagDownloadImageToDisk:
				break;

			default:
				[new_items addObject:item];
				break;
		}
	}

	return new_items;
}

#pragma mark -

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return [self.sidebarItems count];
}

- (NSTableRowView *) tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row
{
	NSInteger sidebar_row = [[self.sidebarItems objectAtIndex:row] integerValue];

    if ((sidebar_row == kSelectionDivider1) || (sidebar_row == kSelectionDivider2)) {
        RFSeparatorCell* separator = [tableView makeViewWithIdentifier:@"SeparatorCell" owner:self];
        return separator;
    }

    RFMenuCell* cell = [tableView makeViewWithIdentifier:@"MenuCell" owner:self];
	cell.sidebarRow = row;

	if (sidebar_row == kSelectionTimeline) {
		cell.titleField.stringValue = @"Timeline";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"bubble.left.and.bubble.right" accessibilityDescription:@"Timeline"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}
	else if (sidebar_row == kSelectionMentions) {
		cell.titleField.stringValue = @"Mentions";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"at" accessibilityDescription:@"Mentions"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}
	else if (sidebar_row == kSelectionFavorites) {
		cell.titleField.stringValue = @"Bookmarks";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"star" accessibilityDescription:@"Bookmarks"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}
	else if (sidebar_row == kSelectionDiscover) {
		cell.titleField.stringValue = @"Discover";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:@"Discover"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}
    else if (sidebar_row == kSelectionPosts) {
        cell.titleField.stringValue = @"Posts";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"doc" accessibilityDescription:@"Posts"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
    }
    else if (sidebar_row == kSelectionPages) {
        cell.titleField.stringValue = @"Pages";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"rectangle.stack" accessibilityDescription:@"Pages"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
    }
    else if (sidebar_row == kSelectionUploads) {
        cell.titleField.stringValue = @"Uploads";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"photo.on.rectangle" accessibilityDescription:@"Uploads"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
    }
	else if (sidebar_row == kSelectionCategories) {
		cell.titleField.stringValue = @"Categories";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"tag" accessibilityDescription:@"Categories"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}
	else if (sidebar_row == kSelectionReplies) {
		cell.titleField.stringValue = @"Replies";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"bubble.left" accessibilityDescription:@"Replies"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}
	else if (sidebar_row == kSelectionBookshelves) {
		cell.titleField.stringValue = @"Bookshelves";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"books.vertical" accessibilityDescription:@"Bookshelves"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}
	else if (sidebar_row == kSelectionMovies) {
		cell.titleField.stringValue = @"Movies";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"movieclapper" accessibilityDescription:@"Movies"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}
	else if (sidebar_row == kSelectionNotes) {
		cell.titleField.stringValue = @"Notes";
		cell.iconView.image = [NSImage rf_imageWithSystemSymbolName:@"note" accessibilityDescription:@"Notes"];
		if (self.window.isKeyWindow) {
			cell.iconView.alphaValue = 1.0;
		}
		else {
			cell.iconView.alphaValue = 0.5;
		}
	}

	return cell;
}

- (BOOL) tableView:(NSTableView *)tableView shouldSelectRow:(NSInteger)row
{
	NSInteger sidebar_row = [[self.sidebarItems objectAtIndex:row] integerValue];

	if (sidebar_row == kSelectionTimeline) {
		[self showTimeline:nil];
	}
	else if (sidebar_row == kSelectionMentions) {
		[self showMentions:nil];
	}
	else if (sidebar_row == kSelectionFavorites) {
		[self showFavorites:nil];
	}
	else if (sidebar_row == kSelectionDiscover) {
		[self showDiscover:nil];
	}
    else if (sidebar_row == kSelectionDivider1) {
        // separator
        return NO;
    }
	else if (sidebar_row == kSelectionPosts) {
		[self showPosts:nil];
	}
	else if (sidebar_row == kSelectionPages) {
		[self showPages:nil];
	}
	else if (sidebar_row == kSelectionUploads) {
		[self showUploads:nil];
	}
	else if (sidebar_row == kSelectionCategories) {
		[self showCategories:nil];
	}
	else if (sidebar_row == kSelectionDivider2) {
		// separator
		return NO;
	}
	else if (sidebar_row == kSelectionReplies) {
		[self showReplies:nil];
	}
	else if (sidebar_row == kSelectionBookshelves) {
		[self showBookshelves:nil];
	}
	else if (sidebar_row == kSelectionMovies) {
		[self showMovies:nil];
	}
	else if (sidebar_row == kSelectionNotes) {
		[self showNotes:nil];
	}

	return YES;
}

- (CGFloat) tableView:(NSTableView *)tableView heightOfRow:(NSInteger)row
{
	NSInteger sidebar_row = [[self.sidebarItems objectAtIndex:row] integerValue];

	if ((sidebar_row == kSelectionDivider1) || (sidebar_row == kSelectionDivider2)) {
        return 10;
    }
    else {
        return tableView.rowHeight;
    }
}

#pragma mark -

- (CGFloat) splitView:(NSSplitView *)splitView constrainMinCoordinate:(CGFloat)proposedMinimumPosition ofSubviewAt:(NSInteger)dividerIndex
{
	return 150;
}

- (CGFloat) splitView:(NSSplitView *)splitView constrainMaxCoordinate:(CGFloat)proposedMinimumPosition ofSubviewAt:(NSInteger)dividerIndex
{
	return 320;
}

- (BOOL) splitView:(NSSplitView *)splitView shouldAdjustSizeOfSubview:(NSView *)view
{
	if (view == self.containerView) {
		return YES;
	}
	else {
		return NO;
	}
}

#pragma mark -

- (NSArray<NSToolbarItemIdentifier> *) toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar
{
	return @[ @"ProfileBox", NSToolbarFlexibleSpaceItemIdentifier, @"UploadButton", @"RecordAudioNote", @"NewNote", @"NewPost" ];
}

- (NSArray<NSToolbarItemIdentifier> *) toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
	NSMutableArray* items = [NSMutableArray array];

	[items addObject:@"ProfileBox"];
	[items addObject:NSToolbarFlexibleSpaceItemIdentifier];

	if (self.selectedTimeline == kSelectionUploads) {
		[items addObject:@"UploadButton"];
	}
	else if (self.selectedTimeline == kSelectionNotes) {
		if ([RFSettings boolForKey:kIsUsingAI]) {
			[items addObject:@"RecordAudioNote"];
		}
		[items addObject:@"NewNote"];
	}

	[items addObject:@"NewPost"];

	return items;
}

- (NSToolbarItem *) toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSToolbarItemIdentifier)itemIdentifier willBeInsertedIntoToolbar:(BOOL)flag
{
    if ([itemIdentifier isEqualToString:@"ProfileBox"]) {
        NSToolbarItem* item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
        item.view = self.profileBox;
		item.bordered = NO;
        return item;
    }
    else if ([itemIdentifier isEqualToString:@"NewPost"]) {
		// for newer macOS, position image more explicitly
		if (@available(macOS 15.0, *)) {
			NSImage* button_img = [NSImage imageWithSystemSymbolName:@"square.and.pencil" accessibilityDescription:@"New Post"];

			NSButton* button = [[NSButton alloc] initWithFrame:NSMakeRect(0, 5, 35, 30)];
			button.image = button_img;
			button.imagePosition = NSImageOnly;
			button.target = nil;
			button.action = @selector(newDocument:);

			NSToolbarItem* item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
			item.view = button;
			return item;
		}
		else {
			NSToolbarItem* item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
			item.label = @"New Post";
			item.image = [NSImage imageWithSystemSymbolName:@"square.and.pencil" accessibilityDescription:@"New Post"];
			item.target = nil;
			item.action = @selector(newDocument:);
			return item;
		}
    }
	else if ([itemIdentifier isEqualToString:@"RecordAudioNote"]) {
		NSToolbarItem* item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
		item.label = @"Dictate...";
		item.toolTip = @"Dictate Note";
		item.view = [NSButton buttonWithTitle:@"Dictate..." target:self action:@selector(recordAudioNote:)];
		return item;
	}
	else if ([itemIdentifier isEqualToString:@"NewNote"]) {
		NSToolbarItem* item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
		item.label = @"New Note";
		item.view = [NSButton buttonWithTitle:@"New Note" target:nil action:@selector(newNote:)];
		return item;
	}
	else if ([itemIdentifier isEqualToString:@"UploadButton"]) {
		NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
		NSButton *uploadButton = [NSButton buttonWithTitle:@"Upload..." target:nil action:@selector(promptForUpload:)];
		uploadButton.bordered = YES;
		item.view = uploadButton;
		return item;
	}
    else {
        return nil;
    }
}

@end
