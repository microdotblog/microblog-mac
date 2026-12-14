//
//  RFPostController.m
//  Snippets
//
//  Created by Manton Reece on 10/4/17.
//  Copyright © 2017 Riverfold Software. All rights reserved.
//

#import "RFPostController.h"

#import "RFConstants.h"
#import "RFMacros.h"
#import "RFClient.h"
#import "RFPhoto.h"
#import "RFPhotoCell.h"
#import "RFCategoryCell.h"
#import "MBCrosspostCell.h"
#import "RFBlogsController.h"
#import "RFPhotoAltController.h"
#import "RFMicropub.h"
#import "RFPost.h"
#import "RFSettings.h"
#import "RFHighlightingTextStorage.h"
#import "MBMarkdownTextView.h"
#import "MBUploadProgress.h"
#import "UUString.h"
#import "UUDate.h"
#import "RFXMLRPCRequest.h"
#import "RFXMLRPCParser.h"
#import "SAMKeychain.h"
#import "NSAlert+Extras.h"
#import "NSError+Extras.h"
#import "NSImage+Extras.h"
#import "NSString+Extras.h"
#import "NSAppearance+Extras.h"
#import "MMMarkdown.h"
#import "RFAutoCompleteCache.h"
#import "RFUserCache.h"
#import "MBSelectiveUsernamesController.h"
#import "MBDateController.h"
#import "SDAVAssetExportSession.h"
#import <AVFoundation/AVFoundation.h>
@import PhotosUI;
@import UniformTypeIdentifiers;

static NSString* const kPhotoCellIdentifier = @"PhotoCell";
static NSString* const kCategoryCellIdentifier = @"CategoryCell";
static NSString* const kCrosspostCellIdentifier = @"CrosspostCell";
static CGFloat const kTextViewTitleHiddenTop = 14;
static CGFloat const kTextViewTitleShownTop = 54;
static NSTimeInterval const kInitialCategoryResetDelay = 1.0;
static NSTimeInterval const kAttachmentProgressDelay = 0.05;
static NSTimeInterval const kServerAutosaveDelay = 10.0;
static NSTimeInterval const kServerAutosaveMinimumInterval = 30.0;
static NSInteger const kMaxSummaryChecks = 40;
static const NSInteger kVideoProcessingMaxAttempts = 30;
static const NSTimeInterval kVideoProcessingPollInterval = 2.0;
static const CGFloat kPhotoLibraryTrayHeight = 155;

@interface RFPhotoLibraryThumbnailView : NSImageView
@end

@implementation RFPhotoLibraryThumbnailView

- (void) drawRect:(NSRect)dirtyRect
{
	[[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:4 yRadius:4] addClip];
	NSImage* image = self.image;
	if ((image.size.width > 0) && (image.size.height > 0)) {
		CGFloat side = MIN(image.size.width, image.size.height);
		NSRect source = NSMakeRect((image.size.width - side) / 2, (image.size.height - side) / 2, side, side);
		[image drawInRect:self.bounds fromRect:source operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
	}
}

@end

@interface RFPhotoLibraryItem : NSCollectionViewItem
@property (copy, nonatomic) NSString* assetIdentifier;
@property (assign, nonatomic) PHImageRequestID imageRequest;
@end

@implementation RFPhotoLibraryItem

- (void) loadView
{
	RFPhotoLibraryThumbnailView* image_view = [[RFPhotoLibraryThumbnailView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
	self.view = image_view;
	self.imageView = image_view;
}

- (void) prepareForReuse
{
	[super prepareForReuse];
	[[PHImageManager defaultManager] cancelImageRequest:self.imageRequest];
	self.assetIdentifier = nil;
	self.imageView.image = nil;
}

- (void) dealloc
{
	[[PHImageManager defaultManager] cancelImageRequest:self.imageRequest];
}

@end

@interface RFPhotoLibraryController : NSViewController <NSCollectionViewDataSource, NSCollectionViewDelegate, PHPhotoLibraryChangeObserver>
@property (strong, nonatomic) NSColor* backgroundColor;
@property (strong, nonatomic) NSCollectionView* collectionView;
@property (strong, nonatomic) NSTextField* messageLabel;
@property (strong, nonatomic) NSButton* settingsButton;
@property (strong, nonatomic) PHFetchResult* assets;
@property (copy, nonatomic) void (^selectAsset)(PHAsset* asset);
@property (assign, nonatomic) BOOL observing;
@property (assign, nonatomic) BOOL requestingAccess;
@end

@implementation RFPhotoLibraryController

- (void) loadView
{
	NSScrollView* scroll_view = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 500, 100)];
	scroll_view.borderType = NSNoBorder;
	scroll_view.drawsBackground = YES;
	scroll_view.backgroundColor = self.backgroundColor;
	scroll_view.contentView.drawsBackground = YES;
	scroll_view.contentView.backgroundColor = self.backgroundColor;
	scroll_view.hasHorizontalScroller = YES;
	scroll_view.scrollerStyle = NSScrollerStyleOverlay;
	scroll_view.horizontalScrollElasticity = NSScrollElasticityAllowed;
	scroll_view.verticalScrollElasticity = NSScrollElasticityNone;
	NSCollectionViewFlowLayout* layout = [[NSCollectionViewFlowLayout alloc] init];
	layout.scrollDirection = NSCollectionViewScrollDirectionHorizontal;
	layout.itemSize = NSMakeSize(100, 100);
	layout.minimumLineSpacing = 10;
	layout.minimumInteritemSpacing = 5;
	self.collectionView = [[NSCollectionView alloc] initWithFrame:scroll_view.bounds];
	self.collectionView.collectionViewLayout = layout;
	self.collectionView.backgroundColors = @[self.backgroundColor];
	self.collectionView.selectable = YES;
	self.collectionView.dataSource = self;
	self.collectionView.delegate = self;
	[self.collectionView registerClass:[RFPhotoLibraryItem class] forItemWithIdentifier:@"LibraryPhoto"];
	scroll_view.documentView = self.collectionView;
	NSView* container = [[NSView alloc] initWithFrame:scroll_view.frame];
	self.view = container;
	scroll_view.translatesAutoresizingMaskIntoConstraints = NO;
	[container addSubview:scroll_view];
	self.messageLabel = [NSTextField wrappingLabelWithString:@""];
	self.messageLabel.textColor = [NSColor secondaryLabelColor];
	self.messageLabel.alignment = NSTextAlignmentCenter;
	self.messageLabel.translatesAutoresizingMaskIntoConstraints = NO;
	[container addSubview:self.messageLabel];
	self.settingsButton = [NSButton buttonWithTitle:@"Open Photos Settings…" target:self action:@selector(openPhotoSettings:)];
	self.settingsButton.controlSize = NSControlSizeSmall;
	self.settingsButton.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
	self.settingsButton.translatesAutoresizingMaskIntoConstraints = NO;
	self.settingsButton.hidden = YES;
	[container addSubview:self.settingsButton];
	[NSLayoutConstraint activateConstraints:@[
		[scroll_view.topAnchor constraintEqualToAnchor:container.topAnchor],
		[scroll_view.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
		[scroll_view.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
		[scroll_view.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
		[self.messageLabel.centerYAnchor constraintEqualToAnchor:container.centerYAnchor constant:-14],
		[self.messageLabel.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:20],
		[self.messageLabel.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-20],
		[self.settingsButton.topAnchor constraintEqualToAnchor:self.messageLabel.bottomAnchor constant:10],
		[self.settingsButton.centerXAnchor constraintEqualToAnchor:container.centerXAnchor]
	]];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applicationDidBecomeActive:) name:NSApplicationDidBecomeActiveNotification object:NSApp];
}

- (void) openPhotoSettings:(id)sender
{
	[[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"]];
}

- (void) applicationDidBecomeActive:(NSNotification *)notification
{
	if (self.view.window && !self.view.hiddenOrHasHiddenAncestor) {
		[self refreshPhotos];
	}
}

- (void) refreshPhotos
{
	PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
	self.settingsButton.hidden = YES;
	if (status == PHAuthorizationStatusNotDetermined) {
		self.messageLabel.hidden = NO;
		self.messageLabel.stringValue = @"Allow Photos access to show recent photos here, or use Browse Library…";
		if (!self.requestingAccess) {
			self.requestingAccess = YES;
			[PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus newStatus) {
				RFDispatchMainAsync(^{
					self.requestingAccess = NO;
					[self refreshPhotos];
				});
			}];
		}
		return;
	}
	if ((status != PHAuthorizationStatusAuthorized) && (status != PHAuthorizationStatusLimited)) {
		self.assets = nil;
		[self.collectionView reloadData];
		self.messageLabel.hidden = NO;
		self.settingsButton.hidden = (status == PHAuthorizationStatusRestricted);
		self.messageLabel.stringValue = @"Photos access is off. Allow access in Settings to show recent photos, or use Browse Library… below.";
		return;
	}
	if (!self.observing) {
		[[PHPhotoLibrary sharedPhotoLibrary] registerChangeObserver:self];
		self.observing = YES;
	}
	PHFetchOptions* options = [[PHFetchOptions alloc] init];
	options.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:NO]];
	options.fetchLimit = 200;
	self.assets = [PHAsset fetchAssetsWithMediaType:PHAssetMediaTypeImage options:options];
	[self.collectionView reloadData];
	self.messageLabel.stringValue = @"No photos available. Use Browse Library… to choose photos.";
	self.messageLabel.hidden = (self.assets.count > 0);
}

- (void) photoLibraryDidChange:(PHChange *)changeInstance
{
	RFDispatchMainAsync(^{ [self refreshPhotos]; });
}

- (NSInteger) collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section
{
	return self.assets.count;
}

- (NSCollectionViewItem *) collectionView:(NSCollectionView *)collectionView itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath
{
	RFPhotoLibraryItem* item = (RFPhotoLibraryItem *)[collectionView makeItemWithIdentifier:@"LibraryPhoto" forIndexPath:indexPath];
	PHAsset* asset = [self.assets objectAtIndex:indexPath.item];
	[[PHImageManager defaultManager] cancelImageRequest:item.imageRequest];
	item.assetIdentifier = asset.localIdentifier;
	item.imageView.image = nil;
	[item.imageView setAccessibilityLabel:@"Attach photo"];
	PHImageRequestOptions* options = [[PHImageRequestOptions alloc] init];
	options.networkAccessAllowed = YES;
	CGFloat scale = self.view.window.backingScaleFactor ?: 2;
	__weak RFPhotoLibraryItem* weak_item = item;
	item.imageRequest = [[PHImageManager defaultManager] requestImageForAsset:asset targetSize:NSMakeSize(100 * scale, 100 * scale) contentMode:PHImageContentModeAspectFill options:options resultHandler:^(NSImage* image, NSDictionary* info) {
		RFDispatchMainAsync(^{
			RFPhotoLibraryItem* current_item = weak_item;
			if ([current_item.assetIdentifier isEqualToString:asset.localIdentifier] && image) {
				current_item.imageView.image = image;
			}
		});
	}];
	return item;
}

- (void) collectionView:(NSCollectionView *)collectionView didSelectItemsAtIndexPaths:(NSSet *)indexPaths
{
	NSIndexPath* index_path = indexPaths.anyObject;
	[collectionView deselectAll:nil];
	if (index_path && (index_path.item < self.assets.count) && self.selectAsset) {
		self.selectAsset([self.assets objectAtIndex:index_path.item]);
	}
}

- (void) dealloc
{
	if (self.observing) {
		[[PHPhotoLibrary sharedPhotoLibrary] unregisterChangeObserver:self];
	}
}

@end

@interface RFPostController() <PHPickerViewControllerDelegate>

@property (strong, nonatomic) RFPhotoLibraryController* libraryPicker;
@property (strong, nonatomic) PHPickerViewController* libraryBrowser;
@property (strong, nonatomic) id libraryKeyMonitor;
@property (strong, nonatomic) NSView* libraryTray;
@property (strong, nonatomic) NSBox* libraryBackground;
@property (strong, nonatomic) NSLayoutConstraint* libraryTrayHeight;
@property (strong, nonatomic) NSLayoutConstraint* libraryAttachmentSpacing;
@property (strong, nonatomic) NSTextField* libraryStatus;
@property (strong, nonatomic) NSProgressIndicator* libraryProgress;
@property (strong, nonatomic) NSMutableArray* libraryImportQueue;
@property (strong, nonatomic) NSMutableArray* libraryTemporaryURLs;
@property (strong, nonatomic) NSMutableSet* libraryPendingIdentifiers;
@property (assign, nonatomic) BOOL libraryImportInProgress;
@property (assign, nonatomic) BOOL hasClosed;
@property (strong, nonatomic) RFClient* summaryClient;
@property (assign, nonatomic) BOOL isEditingExistingPost;

@property (strong, nonatomic) NSString* activeReplacementString;
@property (strong, atomic) NSMutableArray* autoCompleteData;
@property (assign, nonatomic) BOOL resettingAutoComplete;
@property (strong, nonatomic, nullable) MBUploadProgress* videoUploader;
@property (assign, nonatomic) NSInteger pendingAttachmentSlots;
@property (strong, nonatomic) NSTimer* serverAutosaveTimer;
@property (strong, nonatomic) NSDate* serverAutosaveLastSavedAt;
@property (strong, nonatomic) NSString* serverAutosaveSavedFingerprint;
@property (strong, nonatomic) NSString* serverAutosaveFailedFingerprint;
@property (strong, nonatomic) NSString* serverAutosaveSiteID;
@property (strong, nonatomic) NSString* boundDestinationUID;
@property (strong, nonatomic) NSString* savedEditorFingerprint;
@property (assign, nonatomic) BOOL serverAutosaveStarted;
@property (assign, nonatomic) BOOL serverAutosaveStopped;
@property (assign, nonatomic) BOOL serverAutosaveRequestInFlight;
@property (assign, nonatomic) BOOL serverAutosaveTerminalFailure;
@property (assign, nonatomic) BOOL serverAutosavePausedForManualAction;
@property (assign, nonatomic) BOOL serverAutosaveHasShownStatus;
@property (copy, nonatomic) void (^serverAutosaveStatusHandler)(NSString* status);
@property (copy, nonatomic) void (^pendingManualAction)(void);
@property (copy, nonatomic) NSArray* pendingSavedMediaURLs;
@property (copy, nonatomic) NSDictionary* pendingSavedMediaPayload;

- (void) refreshSavedDraftMediaWithCompletion:(void (^)(void))completionHandler;
- (void) serverAutosaveContentDidChange;
- (void) scheduleServerAutosaveAfterDelay:(NSTimeInterval)delay;
- (void) performServerAutosave;
- (void) performManualActionAfterAutosave:(void (^)(void))action;
- (void) resumeServerAutosaveAfterManualAction;
- (void) refreshServerAutosaveIdentityIfNeeded;

@end

@implementation RFPostController

- (id) init
{
	self = [super initWithNibName:@"Post" bundle:nil];
	if (self) {
		self.attachedPhotos = @[];
		self.queuedPhotos = @[];
		self.categories = @[];
		self.crosspostServices = @[];
		self.selectedCategories = @[];
		self.selectedCrosspostUIDs = @[];
		self.channel = @"default";
	}
	
	return self;
}

- (id) initWithPost:(RFPost *)post
{
	self = [self init];
	if (self) {
		self.editingPost = post;
		self.isEditingExistingPost = YES;
		self.initialText = post.text;
		self.isReply = post.isReply;
		if (post.isReply) {
			self.isShowingTitle = NO;
		}
		else {
			self.isShowingTitle = YES;
		}
		self.channel = self.editingPost.channel;
		self.selectedCategories = self.editingPost.categories;
		self.selectedCrosspostUIDs = self.editingPost.syndication;
	}
	
	return self;
}

- (id) initWithChannel:(NSString *)channel
{
	self = [self init];
	if (self) {
		self.channel = channel;
		self.isShowingTitle = YES;
	}
	
	return self;
}

- (id) initWithText:(NSString *)text
{
	self = [self init];
	if (self) {
		self.initialText = text;
	}
	
	return self;
}

- (id) initWithPhoto:(RFPhoto *)photo
{
	self = [self init];
	if (self) {
		self.attachedPhotos = @[ photo ];
	}

	return self;
}

- (id) initWithCategoryName:(NSString *)categoryName
{
	self = [self init];
	if (self && categoryName.length > 0) {
		self.initialCategoryName = categoryName;
		self.categories = @[ categoryName ];
		self.selectedCategories = @[ categoryName ];
		self.isShowingCategories = YES;
	}

	return self;
}

- (id) initWithPostID:(NSString *)postID username:(NSString *)username
{
	self = [self init];
	if (self) {
		self.isReply = YES;
		self.replyPostID = postID;
		self.replyUsername = username;
	}
	
	return self;
}

- (void) dealloc
{
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(resetInitialCategoryDisplay) object:nil];
	[self.serverAutosaveTimer invalidate];

	for (RFPhoto* photo in self.attachedPhotos) {
		[photo removeTemporaryVideo];
	}
}

- (void) viewDidLoad
{
	[super viewDidLoad];

	[self setupTitle];
	[self setupText];
	[self setupCollectionView];
	[self setupSummary];
	[self setupBlogName];
	[self setupButtons];
	[self setupUsernames];
	[self setupNotifications];
	[self refreshDestinationsFromCache];

	[self updateTitleHeaderWithAnimation:NO];

	if (!self.editingPost && !self.isReply) {
		self.isShowingCategories = [[NSUserDefaults standardUserDefaults] boolForKey:kIsShowingCategories];
		self.isShowingCrosspostServices = [[NSUserDefaults standardUserDefaults] boolForKey:kIsShowingCrosspostServices];
	}
	if (self.initialCategoryName.length > 0) {
		self.isShowingCategories = YES;
		[self.categoriesCollectionView reloadData];
		[self updateCategoriesPane];
	}

	[self downloadCategories];
	[self downloadBlogs];
}

- (void) viewDidAppear
{
	[super viewDidAppear];
}

- (void) viewDidLayout
{
	[super viewDidLayout];
}

- (void) setupTitle
{
	if (self.editingPost) {
		self.titleField.stringValue = self.editingPost.title;
	}
	else if (self.initialTitle.length > 0) {
		self.titleField.stringValue = self.initialTitle;
		self.isShowingTitle = YES;
	}
}

- (void) setupText
{
	[(MBMarkdownTextView *)self.textView setupMarkdownWithFontSize:kDefaultFontSize];
	self.textStorage = (RFHighlightingTextStorage *)self.textView.textStorage;

	NSMutableParagraphStyle* paragraph_style = [self.textView.defaultParagraphStyle mutableCopy];
	if (!paragraph_style) {
		paragraph_style = [[NSMutableParagraphStyle alloc] init];
	}
	paragraph_style.lineSpacing = 2.0;
	self.textView.defaultParagraphStyle = paragraph_style;

	self.textUndoManager = [[NSUndoManager alloc] init];
	
	if (self.replyUsername) {
		self.textView.string = [NSString stringWithFormat:@"@%@ ", self.replyUsername];
	}
	else if (self.initialText) {
		self.textView.string = self.initialText;
	}

	NSFont* normal_font = [NSFont systemFontOfSize:kDefaultFontSize];
	self.textView.typingAttributes = @{
		NSFontAttributeName: normal_font,
		NSParagraphStyleAttributeName: paragraph_style
	};
	[self.textStorage addAttribute:NSParagraphStyleAttributeName value:paragraph_style range:NSMakeRange (0, self.textStorage.length)];
	
	self.textView.delegate = self;
	self.textView.textStorage.delegate = self;
	
	[self updateRemainingChars];
	
	self.photoButton.hidden = ![self canAttachPhotos];
}

- (BOOL) canAttachPhotos
{
	return !self.isReply && ![self isPage] && (!self.editingPost || ([self hasSnippetsBlog] && ![self prefersExternalBlog]));
}

- (void) setupBlogName
{
	if (self.isReply) {
		self.blognameField.hidden = YES;
	}
	else {
		if ([self hasSnippetsBlog] && ![self prefersExternalBlog]) {
			NSString* s = [self currentDestinationName];
			if (s) {
				self.blognameField.stringValue = s;
			}
			else {
				self.blognameField.stringValue = [RFSettings stringForKey:kAccountDefaultSite];
			}
		}
		else if ([self hasMicropubBlog]) {
			NSString* endpoint_s = [RFSettings stringForKey:kExternalMicropubMe];
			NSURL* endpoint_url = [NSURL URLWithString:endpoint_s];
			self.blognameField.stringValue = endpoint_url.host;
		}
		else {
			NSString* endpoint_s = [RFSettings stringForKey:kExternalBlogEndpoint];
			NSURL* endpoint_url = [NSURL URLWithString:endpoint_s];
			self.blognameField.stringValue = endpoint_url.host;
		}

		if ([self.blognameField isKindOfClass:[RFHostnameField class]]) {
			__weak RFPostController* weak_self = self;
			if (self.boundDestinationUID.length > 0) {
				((RFHostnameField*) self.blognameField).mouseDownHandler = nil;
			}
			else {
				((RFHostnameField*) self.blognameField).mouseDownHandler = ^(RFHostnameField* field, NSEvent* event) {
					#pragma unused(field)
					#pragma unused(event)
					[weak_self showBlogsMenu];
				};
			}
		}
		else {
			NSGestureRecognizer* click = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(blogNameClicked:)];
			[self.blognameField addGestureRecognizer:click];
		}
	}

	if ([self.blognameField isKindOfClass:[RFHostnameField class]]) {
		((RFHostnameField*) self.blognameField).showsChevron = (self.boundDestinationUID.length == 0) && [RFBlogsController hasMultipleCachedDestinations];
	}
}

- (void) setupButtons
{
	NSImage* img = [NSImage rf_imageWithSystemSymbolName:@"photo" accessibilityDescription:@"photo"];
	self.photoButton.image = img;
	
	if ([NSAppearance mb_isLiquidGlass]) {
		// add more padding because rounded corners
		self.photoButtonLeftConstraint.constant = 10;
		self.characterCountRightConstraint.constant = 14;
	}
}

- (void) setupUsernames
{
//	self.usernamesController = [[MBSelectiveUsernamesController alloc] initWithCollectionView:self.usernamesCollectionView];
}

- (void) setupCollectionView
{
	self.photosCollectionView.delegate = self;
	self.photosCollectionView.dataSource = self;

	[self.photosCollectionView registerNib:[[NSNib alloc] initWithNibNamed:@"PhotoCell" bundle:nil] forItemWithIdentifier:kPhotoCellIdentifier];

	if (self.attachedPhotos.count > 0) {
		self.photosHeightConstraint.constant = 100;
	}
	else {
		self.photosHeightConstraint.constant = 0;
	}

	// Categories collection view (from XIB) — categories only
	NSCollectionViewFlowLayout* categoriesLayout = [[NSCollectionViewFlowLayout alloc] init];
	categoriesLayout.minimumInteritemSpacing = 4;
	categoriesLayout.minimumLineSpacing = 0;
	self.categoriesCollectionView.collectionViewLayout = categoriesLayout;
	[self.categoriesCollectionView registerNib:[[NSNib alloc] initWithNibNamed:@"CategoryCell" bundle:nil] forItemWithIdentifier:kCategoryCellIdentifier];
	self.categoriesHeightConstraint.constant = 0;

	NSScrollView* categoriesScrollView = self.categoriesCollectionView.enclosingScrollView;
	categoriesScrollView.hasVerticalScroller = YES;
	categoriesScrollView.autohidesScrollers = YES;

	// Crosspost collection view (programmatic)
	NSScrollView* photosScrollView = self.photosCollectionView.enclosingScrollView;
	NSView* superview = categoriesScrollView.superview;

	NSCollectionViewFlowLayout* layout = [[NSCollectionViewFlowLayout alloc] init];
	layout.itemSize = NSMakeSize(120, 30);
	layout.minimumInteritemSpacing = 4;
	layout.minimumLineSpacing = 0;

	NSCollectionView* crosspostCV = [[NSCollectionView alloc] initWithFrame:NSZeroRect];
	crosspostCV.collectionViewLayout = layout;
	crosspostCV.delegate = self;
	crosspostCV.dataSource = self;
	crosspostCV.backgroundColors = @[[NSColor clearColor]];
	[crosspostCV registerNib:[[NSNib alloc] initWithNibNamed:@"CrosspostCell" bundle:nil] forItemWithIdentifier:kCrosspostCellIdentifier];
	self.crosspostCollectionView = crosspostCV;

	NSScrollView* crosspostScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
	crosspostScrollView.documentView = crosspostCV;
	crosspostScrollView.drawsBackground = NO;
	crosspostScrollView.hasVerticalScroller = YES;
	crosspostScrollView.autohidesScrollers = YES;
	crosspostScrollView.translatesAutoresizingMaskIntoConstraints = NO;
	[superview addSubview:crosspostScrollView];

	// Remove existing constraint between categories and photos scroll views
	for (NSLayoutConstraint* constraint in [superview.constraints copy]) {
		if ((constraint.firstItem == photosScrollView && constraint.firstAttribute == NSLayoutAttributeTop && constraint.secondItem == categoriesScrollView) ||
			(constraint.secondItem == photosScrollView && constraint.secondAttribute == NSLayoutAttributeTop && constraint.firstItem == categoriesScrollView)) {
			[superview removeConstraint:constraint];
			break;
		}
	}

	// Insert crosspost scroll view between categories and photos
	self.crosspostHeightConstraint = [crosspostScrollView.heightAnchor constraintEqualToConstant:0];
	[NSLayoutConstraint activateConstraints:@[
		[crosspostScrollView.leadingAnchor constraintEqualToAnchor:superview.leadingAnchor],
		[crosspostScrollView.trailingAnchor constraintEqualToAnchor:superview.trailingAnchor],
		[crosspostScrollView.topAnchor constraintEqualToAnchor:categoriesScrollView.bottomAnchor constant:4],
		[photosScrollView.topAnchor constraintEqualToAnchor:crosspostScrollView.bottomAnchor constant:4],
		self.crosspostHeightConstraint
	]];
}

- (void) setupSummary
{
	self.summaryTextView.font = [NSFont systemFontOfSize:14];
	self.summaryHeightConstraint.constant = 0;
	self.summaryBackgroundView.hidden = YES;
	
	if (self.editingPost && self.editingPost.summary) {
		self.summaryTextView.string = self.editingPost.summary;
		[self summaryTextDidChange:nil];
	}
}

- (void) setupDragging
{
	NSMutableArray* types = [[NSFilePromiseReceiver readableDraggedTypes] mutableCopy];
	[types addObject:NSPasteboardTypeFileURL];
	[self.textView registerForDraggedTypes:types];
}

- (void) setupNotifications
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(attachFilesNotification:) name:kAttachFilesNotification object:self.textView];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updatedBlogNotification:) name:kUpdatedBlogNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(removeAttachedPhotoNotification:) name:kRemoveAttachedPhotoNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handleAutoCompleteNotification:) name:kFoundUserAutoCompleteNotification object:self.textView];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(resetAutoCompleteNotification:) name:kResetUserAutoCompleteNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(postingCheckboxChangedNotification:) name:kPostingCheckboxChangedNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(summaryTextDidChange:) name:NSTextDidChangeNotification object:self.summaryTextView];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(summaryAccountDidChange:) name:kRefreshAccountsNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(summaryAccountDidChange:) name:kSwitchAccountNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(categoryWasRenamedNotification:) name:kCategoryWasRenamedNotification object:nil];
}

#pragma mark -

- (BOOL) isPage
{
	return [self.channel isEqualToString:@"pages"];
}

- (void) blogNameClicked:(NSGestureRecognizer *)gesture
{
	[self showBlogsMenu];
}

- (void) refreshDestinationsFromCache
{
	NSArray* cached_destinations = [RFBlogsController cachedDestinations];
	if (cached_destinations.count > 0) {
		self.destinations = cached_destinations;
	}

	if ([self.blognameField isKindOfClass:[RFHostnameField class]]) {
		((RFHostnameField*) self.blognameField).showsChevron = (self.boundDestinationUID.length == 0) && (cached_destinations.count > 1);
	}
}

- (void) refreshDestinationsCache
{
	if ([RFSettings boolForKey:kExternalBlogIsPreferred]) {
		return;
	}

	[RFBlogsController fetchDestinationsInBackgroundWithCompletion:^(NSArray* destinations) {
		if (destinations.count > 0) {
			self.destinations = destinations;
		}
		[self setupBlogName];
	}];
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(removeAttachedPhoto:) || item.action == @selector(editAttachedPhotoAccessibilityText:)) {
		return !self.isSending && ![self.pendingSavedMediaURLs containsObject:[item.representedObject publishedURL]];
	}
	if (item.action == @selector(sendPost:) || item.action == @selector(save:) || item.action == @selector(schedulePost:)) {
		if (self.isSending || ([self currentText].length == 0 && self.attachedPhotos.count == 0)) {
			return NO;
		}
	}

	if (item.action == @selector(toggleTitleField:)) {
		if ([self isPage]) {
			[item setState:NSControlStateValueOn];
			return NO;
		}
		else if (self.isReply) {
			[item setState:NSControlStateValueOff];
			return NO;
		}
		else if (self.isShowingTitle) {
			[item setState:NSControlStateValueOn];
			return YES;
		}
		else {
			[item setState:NSControlStateValueOff];
			return YES;
		}
	}
	else if (item.action == @selector(toggleCategories:)) {
		if ([self isPage]) {
			[item setState:NSControlStateValueOff];
			return NO;
		}
		else if (self.isReply) {
			[item setState:NSControlStateValueOff];
			return NO;
		}
		else if (self.isShowingCategories) {
			[item setState:NSControlStateValueOn];
			return YES;
		}
		else {
			[item setState:NSControlStateValueOff];
			return YES;
		}
	}
	else if (item.action == @selector(toggleCrossposting:)) {
		if ([self isPage]) {
			[item setState:NSControlStateValueOff];
			return NO;
		}
		else if (self.isReply) {
			[item setState:NSControlStateValueOff];
			return NO;
		}
		else if (self.isShowingCrosspostServices) {
			[item setState:NSControlStateValueOn];
			return YES;
		}
		else {
			[item setState:NSControlStateValueOff];
			return YES;
		}
	}
	else if (item.action == @selector(toggleSummary:)) {
		if ([self isPage]) {
			[item setState:NSControlStateValueOff];
			return NO;
		}
		else if (self.isReply) {
			[item setState:NSControlStateValueOff];
			return NO;
		}
		else if (self.isShowingSummary) {
			[item setState:NSControlStateValueOn];
			return YES;
		}
		else {
			[item setState:NSControlStateValueOff];
			return YES;
		}
	}
	else if (item.action == @selector(save:)) {
		if ([self isPage]) {
			return NO;
		}
		else if ([self isReply]) {
			return NO;
		}
		else {
			return ([RFSettings hasSnippetsBlog] && ![RFSettings prefersExternalBlog]);
		}
	}
	else if (item.action == @selector(schedulePost:)) {
		if (![RFSettings hasSnippetsBlog] || [RFSettings prefersExternalBlog]) {
			return NO;
		}
		else if ([self isPage]) {
			return NO;
		}
		else if ([self isReply]) {
			return NO;
		}
		else if (self.editingPost && !self.editingPost.isDraft) {
			return NO;
		}
		else {
			return YES;
		}
	}
	else {
		return YES;
	}
}

- (void) updateTitleHeader
{
	[self updateTitleHeaderWithAnimation:YES];
}

- (void) updateTitleHeaderWithAnimation:(BOOL)animate
{
	if (self.isShowingTitle) {
		self.titleField.hidden = NO;
		self.titleSeparatorLine.hidden = NO;

		if (animate) {
			self.titleField.animator.alphaValue = 1.0;
			self.titleSeparatorLine.animator.alphaValue = 1.0;
			self.textTopConstraint.animator.constant = kTextViewTitleShownTop;
		}
		else {
			self.titleField.alphaValue = 1.0;
			self.textTopConstraint.constant = kTextViewTitleShownTop;
		}
	}
	else {
		if (animate) {
			[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
				self.titleField.animator.alphaValue = 0.0;
				self.textTopConstraint.animator.constant = kTextViewTitleHiddenTop;
			} completionHandler:^{
				self.titleField.hidden = YES;
				self.titleSeparatorLine.hidden = YES;
				self.titleField.stringValue = @"";
			}];
		}
		else {
			self.titleField.alphaValue = 0.0;
			self.textTopConstraint.constant = kTextViewTitleHiddenTop;
			self.titleField.hidden = YES;
			self.titleSeparatorLine.hidden = YES;
			self.titleField.stringValue = @"";
		}
	}
}

- (void) updateCategoriesPane
{
	if (self.isShowingCategories) {
		CGFloat w = self.categoriesCollectionView.enclosingScrollView.bounds.size.width;
		CGFloat contentHeight = [self calculatedPaneHeightForTitles:[self displayedCategories] inWidth:w];
		CGFloat maxHeight = 120.0;
		self.categoriesHeightConstraint.animator.constant = MIN(contentHeight, maxHeight);
	}
	else {
		self.categoriesHeightConstraint.animator.constant = 0;
	}
}

- (void) updateCrosspostPane
{
	if (self.isShowingCrosspostServices) {
		NSMutableArray* titles = [NSMutableArray array];
		for (NSDictionary* info in self.crosspostServices) {
			NSString* name = info[@"name"];
			if (name) {
				[titles addObject:name];
			}
		}
		CGFloat w = self.crosspostCollectionView.enclosingScrollView.bounds.size.width;
		CGFloat contentHeight = [self calculatedPaneHeightForTitles:titles inWidth:w];
		CGFloat maxHeight = 120.0;
		self.crosspostHeightConstraint.animator.constant = MIN(contentHeight, maxHeight);
	}
	else {
		self.crosspostHeightConstraint.animator.constant = 0;
	}
}

- (void) updateSummaryPane
{
	if (self.isShowingSummary) {
		self.generateSummaryButton.alphaValue = 0;
		self.summaryBackgroundView.hidden = NO;
		[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
			self.summaryHeightConstraint.constant = 75;
		} completionHandler:^{
			self.generateSummaryButton.animator.alphaValue = 1;
			[self.view.window makeFirstResponder:self.summaryTextView];
		}];
	}
	else {
		self.summaryHeightConstraint.animator.constant = 0;
		self.summaryBackgroundView.hidden = YES;
		[self.view.window makeFirstResponder:self.textView];
	}
	
	[self summaryTextDidChange:nil];
}

- (void) updateEditedState
{
	[self updateLibraryAttachmentSpacing];
	NSString* current_fingerprint = [self currentServerAutosaveFingerprint];
	self.view.window.documentEdited = ![current_fingerprint isEqualToString:self.savedEditorFingerprint];
	[self serverAutosaveContentDidChange];
}

- (void) updateGenerateEnabled
{
	self.generateSummaryButton.enabled = !self.summaryClient && [[self currentText] length] > 0;
}

- (NSString *) postButtonTitle
{
	if (self.editingPost && self.editingPost.isDraft) {
		return @"Post";
	}
	else if (self.editingPost) {
		return @"Update";
	}
	else if ([self.channel isEqualToString:@"pages"]) {
		return @"Add Page";
	}
	else {
		return @"Post";
	}
}

- (BOOL) hasPendingVideoTranscodes
{
	for (RFPhoto* photo in self.attachedPhotos) {
		if (photo.isVideo && (photo.thumbnailImage == nil)) {
			return YES;
		}
	}

	return NO;
}

- (BOOL) validateReadyToUploadPost
{
	for (RFPhoto* photo in self.attachedPhotos) {
		if (photo.isUploadingForAltText) {
			[NSAlert rf_showOneButtonAlert:@"Photo Still Uploading" message:@"Please wait for the accessibility photo upload to finish before posting or saving." button:@"OK" completionHandler:NULL];
			return NO;
		}
	}
	if (self.libraryImportQueue.count > 0 || self.pendingAttachmentSlots > 0) {
		[NSAlert rf_showOneButtonAlert:@"Photos Still Loading" message:@"Please wait for your selected photos to finish loading before posting." button:@"OK" completionHandler:NULL];
		return NO;
	}

	if ([self hasPendingVideoTranscodes]) {
		[NSAlert rf_showOneButtonAlert:@"Video Still Processing" message:@"Please wait for the video preview to finish before posting." button:@"OK" completionHandler:NULL];
		return NO;
	}

	return YES;
}

- (CGFloat) widthForCheckboxTitle:(NSString *)title
{
	NSDictionary* attrs = @{NSFontAttributeName: [NSFont systemFontOfSize:13]};
	CGFloat textWidth = ceil([title sizeWithAttributes:attrs].width);
	return textWidth + 40; // checkbox indicator + margins
}

- (CGFloat) calculatedPaneHeightForTitles:(NSArray *)titles inWidth:(CGFloat)availableWidth
{
	if (titles.count == 0) {
		return 30.0;
	}
	if (availableWidth <= 0) {
		availableWidth = 400;
	}

	CGFloat spacing = 4;
	CGFloat currentRowWidth = 0;
	NSInteger rows = 1;

	for (NSString* title in titles) {
		CGFloat itemWidth = [self widthForCheckboxTitle:title];

		if (currentRowWidth > 0 && currentRowWidth + spacing + itemWidth > availableWidth) {
			rows++;
			currentRowWidth = itemWidth;
		}
		else {
			if (currentRowWidth > 0) {
				currentRowWidth += spacing;
			}
			currentRowWidth += itemWidth;
		}
	}

	return rows * 30.0;
}

#pragma mark -

- (NSUndoManager *) undoManagerForTextView:(NSTextView *)textView
{
	return self.textUndoManager;
}

- (void) closeWithoutSaving
{
	self.isSent = YES;
	self.isSending = NO;
	[self stopServerAutosave];
	
	[[NSNotificationCenter defaultCenter] postNotificationName:kPostStopProgressNotification object:self];
	[[NSNotificationCenter defaultCenter] postNotificationName:kClosePostingNotification object:self];
	[[NSNotificationCenter defaultCenter] postNotificationName:kCheckTimelineNotification object:self];

	[self closeWindow];
}

- (void) finishClose
{
	[self.libraryProgress stopAnimation:nil];
	self.libraryProgress.hidden = YES;
	self.hasClosed = YES;
	[self stopGeneratingSummary];
	self.libraryPicker.selectAsset = nil;
	self.libraryBrowser.delegate = nil;
	if (self.libraryKeyMonitor) {
		[NSEvent removeMonitor:self.libraryKeyMonitor];
		self.libraryKeyMonitor = nil;
	}
	for (NSURL* url in self.libraryTemporaryURLs) {
		[[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
	}
	[self.libraryTemporaryURLs removeAllObjects];
	if (!self.isReply && !self.isSent && !self.editingPost) {
//		NSString* title = [self currentTitle];
//		NSString* draft = [self currentText];
	}
}

- (void) closeWindow
{
	[self.view.window performClose:nil];
}

- (IBAction) toggleTitleField:(id)sender
{
	self.isShowingTitle = !self.isShowingTitle;
	if (self.isShowingTitle) {
		[self.textView.window makeFirstResponder:self.titleField];
	}
	else {
		[self.textView.window makeFirstResponder:self.textView];
	}
	
	[self updateTitleHeader];
}

- (IBAction) toggleCategories:(id)sender
{
	BOOL was_showing_categories = self.isShowingCategories;

	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(resetInitialCategoryDisplay) object:nil];
	if (!was_showing_categories && self.initialCategoryName.length > 0) {
		[self resetInitialCategoryDisplay];
	}

	self.isShowingCategories = !self.isShowingCategories;
	[[NSUserDefaults standardUserDefaults] setBool:self.isShowingCategories forKey:kIsShowingCategories];

	[self.categoriesCollectionView reloadData];
	[self updateCategoriesPane];

	if (was_showing_categories && self.initialCategoryName.length > 0) {
		[self performSelector:@selector(resetInitialCategoryDisplay) withObject:nil afterDelay:kInitialCategoryResetDelay];
	}
}

- (IBAction) toggleCrossposting:(id)sender
{
	self.isShowingCrosspostServices = !self.isShowingCrosspostServices;
	[[NSUserDefaults standardUserDefaults] setBool:self.isShowingCrosspostServices forKey:kIsShowingCrosspostServices];

	[self.crosspostCollectionView reloadData];
	[self updateCrosspostPane];
}

- (IBAction) toggleSummary:(id)sender
{
	self.isShowingSummary = !self.isShowingSummary;

	[self updateSummaryPane];
}

//- (IBAction) close:(id)sender
//{
//	[[NSNotificationCenter defaultCenter] postNotificationName:kClosePostingNotification object:self];
//}

- (void) attachExternalPhoto:(NSString *)url altText:(NSString *)altText
{
	if (self.isSending || self.hasClosed) {
		return;
	}
	RFPhoto* new_photo = [[RFPhoto alloc] init];
	new_photo.publishedURL = url;
	new_photo.altText = altText;
	
	self.attachedPhotos = @[ new_photo ];
	[self.photosCollectionView reloadData];

	self.photosHeightConstraint.animator.constant = 100;

	[self checkMediaEndpoint];
	[self updateEditedState];
}

- (BOOL) validatePhotoURLsForAttachment:(NSArray *)photoURLs
{
	if (self.isSending || self.hasClosed) {
		return NO;
	}
	if (self.isEditingExistingPost && [self hasVideoURLs:photoURLs]) {
		[NSAlert rf_showOneButtonAlert:@"Photos Only" message:@"Only photos can be attached while editing an existing post." button:@"OK" completionHandler:NULL];
		return NO;
	}
	return YES;
}

- (void) attachPhotos:(NSArray *)photoURLs
{
	if (![self validatePhotoURLsForAttachment:photoURLs]) {
		return;
	}
	NSMutableArray* new_photos = [self.attachedPhotos mutableCopy];
	BOOL too_many_photos = NO;

	for (NSURL* file_url in photoURLs) {
		// Bail out if we've exceeded the 10-item limit per post
		if (new_photos.count >= 10) {
			too_many_photos = YES;
			break;
		}

		NSArray* video_extensions = @[ @"mov", @"m4v", @"mp4" ];
		if ([video_extensions containsObject:[[file_url pathExtension] lowercaseString]]) {
			AVURLAsset* asset = [AVURLAsset assetWithURL:file_url];
			RFPhoto* photo = [[RFPhoto alloc] initWithThumbnail:nil];
			photo.videoAsset = asset;
			photo.isVideo = YES;
			[new_photos addObject:photo];

			[self startProgressAnimation];
			[photo transcodeVideo:^(NSURL* new_url) {
				if ([self checkVideoFile:new_url]) {
					AVURLAsset* new_asset = [AVURLAsset assetWithURL:new_url];
					NSError* error = nil;
					AVAssetImageGenerator* imageGenerator = [[AVAssetImageGenerator alloc] initWithAsset:new_asset];
					CGImageRef cgImage = [imageGenerator copyCGImageAtTime:CMTimeMake(0, 1) actualTime:nil error:&error];
					NSMutableArray* current_photos = [self.attachedPhotos mutableCopy];
					NSUInteger photo_index = [current_photos indexOfObjectIdenticalTo:photo];
					if (photo_index != NSNotFound) {
						photo.videoAsset = new_asset;
						photo.thumbnailImage = [[NSImage alloc] initWithCGImage:cgImage size:CGSizeZero];
						self.attachedPhotos = current_photos;
					}
					else {
						[photo removeTemporaryVideo];
					}
					[self stopProgressAnimation];
					[self.photosCollectionView reloadData];

					CGImageRelease (cgImage);
				}
				else {
					NSMutableArray* current_photos = [self.attachedPhotos mutableCopy];
					NSUInteger photo_index = [current_photos indexOfObjectIdenticalTo:photo];
					if (photo_index != NSNotFound) {
						[current_photos removeObjectAtIndex:photo_index];
						self.attachedPhotos = current_photos;
					}
					[self stopProgressAnimation];
					[photo removeTemporaryVideo];
					[self.photosCollectionView reloadData];
				}
			}];
		}
		else if ([[[file_url pathExtension] lowercaseString] isEqualToString:@"gif"]) {
			NSImage* img = [[NSImage alloc] initWithContentsOfURL:file_url];
			RFPhoto* photo = [[RFPhoto alloc] initWithThumbnail:img];
			photo.isGIF = YES;
			photo.fileURL = file_url;
			[new_photos addObject:photo];
		}
		else if ([[[file_url pathExtension] lowercaseString] isEqualToString:@"png"]) {
			NSImage* img = [[NSImage alloc] initWithContentsOfURL:file_url];
			RFPhoto* photo = [[RFPhoto alloc] initWithThumbnail:img];
			photo.isPNG = YES;
			photo.fileURL = file_url;
			[new_photos addObject:photo];
		}
		else {
			NSImage* img = [[NSImage alloc] initWithContentsOfURL:file_url];
			NSImage* scaled_img;
			if ([RFSettings isPremium]) {
				scaled_img = [img rf_scaleToSmallestDimension:3000];
			}
			else {
				scaled_img = [img rf_scaleToSmallestDimension:1800];
			}
			RFPhoto* photo = [[RFPhoto alloc] initWithThumbnail:scaled_img];
			[new_photos addObject:photo];
		}
	}

	BOOL did_attach = (new_photos.count > self.attachedPhotos.count);
	self.attachedPhotos = new_photos;
	[self.photosCollectionView reloadData];

	self.photosHeightConstraint.animator.constant = 100;

	[self checkMediaEndpoint];
	[self updateEditedState];

	if (too_many_photos) {
		[NSAlert rf_showOneButtonAlert:@"Only 10 Items Added" message:@"The first 10 items were added to your post." button:@"OK" completionHandler:NULL];
	}
	if (did_attach && (self.libraryImportQueue.count == 0) && (self.libraryTrayHeight.constant > 0)) {
		[self choosePhoto:nil];
	}
}

- (BOOL) hasVideoURLs:(NSArray *)urls
{
	NSArray* video_extensions = @[ @"mov", @"m4v", @"mp4" ];

	for (NSURL* url in urls) {
		if ([video_extensions containsObject:[[url pathExtension] lowercaseString]]) {
			return YES;
		}
	}

	return NO;
}

- (IBAction) choosePhoto:(id)sender
{
	if (self.isSending || ![self canAttachPhotos]) {
		return;
	}

	if (self.libraryTray == nil) {
		[self setupLibraryTray];
	}
	BOOL showing = (self.libraryTrayHeight.constant == 0);
	if (showing) {
		[self makeRoomForLibraryTray];
		[self.libraryPicker refreshPhotos];
	}
	self.libraryTray.hidden = NO;
	self.libraryBackground.hidden = NO;
	self.photoButton.contentTintColor = showing ? [NSColor controlAccentColor] : nil;
	self.photoButton.toolTip = showing ? @"Hide Photos" : @"Show Photos";
	[self.view layoutSubtreeIfNeeded];
	[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
		context.duration = [NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion ? 0 : 0.18;
		context.allowsImplicitAnimation = YES;
		self.libraryTrayHeight.constant = showing ? kPhotoLibraryTrayHeight : 0;
		[self updateLibraryAttachmentSpacing];
		[self.view layoutSubtreeIfNeeded];
	} completionHandler:^{
		// A second click can reverse the animation before this completion runs.
		self.libraryTray.hidden = (self.libraryTrayHeight.constant == 0);
		self.libraryBackground.hidden = self.libraryTray.hidden;
	}];
	if (!showing) {
		[self.view.window makeFirstResponder:self.textView];
	}
}

- (void) updateLibraryAttachmentSpacing
{
	self.libraryAttachmentSpacing.constant = ((self.libraryTrayHeight.constant > 0) && (self.attachedPhotos.count > 0)) ? 10 : 0;
}

- (void) setupLibraryTray
{
	self.libraryImportQueue = [NSMutableArray array];
	self.libraryTemporaryURLs = [NSMutableArray array];
	self.libraryPendingIdentifiers = [NSMutableSet set];
	NSView* tray = [[NSView alloc] initWithFrame:NSZeroRect];
	tray.translatesAutoresizingMaskIntoConstraints = NO;
	tray.wantsLayer = YES;
	tray.layer.masksToBounds = YES;
	tray.hidden = YES;
	self.libraryTray = tray;
	[self.view addSubview:tray];
	NSBox* background = [[NSBox alloc] initWithFrame:NSZeroRect];
	background.boxType = NSBoxCustom;
	background.borderWidth = 0;
	background.cornerRadius = 0;
	background.transparent = NO;
	background.titlePosition = NSNoTitle;
	background.fillColor = [NSColor colorWithName:nil dynamicProvider:^NSColor* (NSAppearance* appearance) {
		NSString* match = [appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
		if ([match isEqualToString:NSAppearanceNameDarkAqua]) {
			return [NSColor colorWithWhite:0.16 alpha:1];
		}
		return [NSColor colorWithSRGBRed:247.0 / 255 green:247.0 / 255 blue:247.0 / 255 alpha:1];
	}];
	background.translatesAutoresizingMaskIntoConstraints = NO;
	background.hidden = YES;
	self.libraryBackground = background;
	[self.view addSubview:background positioned:NSWindowBelow relativeTo:nil];
	[NSLayoutConstraint activateConstraints:@[
		[background.topAnchor constraintEqualToAnchor:tray.topAnchor],
		[background.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
		[background.leadingAnchor constraintEqualToAnchor:tray.leadingAnchor],
		[background.trailingAnchor constraintEqualToAnchor:tray.trailingAnchor]
	]];
	__weak RFPostController* weak_self = self;
	self.libraryKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent* (NSEvent* event) {
		RFPostController* strong_self = weak_self;
		if ((event.keyCode == 53) && (event.window == strong_self.view.window) && (strong_self.libraryTrayHeight.constant > 0) && (strong_self.libraryBrowser == nil) && (event.window.attachedSheet == nil)) {
			[strong_self choosePhoto:nil];
			return nil;
		}
		return event;
	}];

	// Insert the browser between the attached photos and the bottom button bar.
	NSView* photos_view = self.photosCollectionView.enclosingScrollView;
	for (NSLayoutConstraint* constraint in [self.view.constraints copy]) {
		if ((constraint.firstItem == self.photoButton) && (constraint.firstAttribute == NSLayoutAttributeTop) && (constraint.secondItem == photos_view)) {
			constraint.active = NO;
		}
	}
	self.libraryTrayHeight = [tray.heightAnchor constraintEqualToConstant:0];
	self.libraryAttachmentSpacing = [tray.topAnchor constraintEqualToAnchor:photos_view.bottomAnchor];
	[NSLayoutConstraint activateConstraints:@[
		self.libraryAttachmentSpacing,
		[tray.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[tray.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
		[self.photoButton.topAnchor constraintEqualToAnchor:tray.bottomAnchor constant:1],
		self.libraryTrayHeight
	]];

	self.libraryPicker = [[RFPhotoLibraryController alloc] init];
	self.libraryPicker.backgroundColor = background.fillColor;
	self.libraryPicker.selectAsset = ^(PHAsset* asset) {
		[weak_self enqueueLibraryPhoto:asset identifier:asset.localIdentifier];
		[weak_self importNextLibraryPhoto];
	};
	[self addChildViewController:self.libraryPicker];
	NSView* picker_view = self.libraryPicker.view;
	picker_view.translatesAutoresizingMaskIntoConstraints = NO;
	NSView* picker_container = [[NSView alloc] initWithFrame:NSZeroRect];
	picker_container.translatesAutoresizingMaskIntoConstraints = NO;
	picker_container.wantsLayer = YES;
	picker_container.layer.masksToBounds = YES;
	[tray addSubview:picker_container];
	[picker_container addSubview:picker_view];

	NSButton* files_button = [NSButton buttonWithTitle:@"Open File…" target:self action:@selector(choosePhotoFiles:)];
	files_button.controlSize = NSControlSizeSmall;
	files_button.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
	[files_button setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
	files_button.translatesAutoresizingMaskIntoConstraints = NO;
	[tray addSubview:files_button];
	NSButton* browse_button = [NSButton buttonWithTitle:@"Browse Library…" target:self action:@selector(browsePhotoLibrary:)];
	browse_button.controlSize = NSControlSizeSmall;
	browse_button.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
	[browse_button setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
	browse_button.translatesAutoresizingMaskIntoConstraints = NO;
	[tray addSubview:browse_button];
	self.libraryStatus = [NSTextField labelWithString:@""];
	self.libraryStatus.font = [NSFont systemFontOfSize:11];
	self.libraryStatus.textColor = [NSColor secondaryLabelColor];
	self.libraryStatus.lineBreakMode = NSLineBreakByTruncatingTail;
	self.libraryStatus.translatesAutoresizingMaskIntoConstraints = NO;
	[self.libraryStatus setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
	[tray addSubview:self.libraryStatus];
	self.libraryProgress = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
	self.libraryProgress.style = NSProgressIndicatorStyleSpinning;
	self.libraryProgress.controlSize = NSControlSizeSmall;
	self.libraryProgress.indeterminate = YES;
	self.libraryProgress.displayedWhenStopped = NO;
	self.libraryProgress.hidden = YES;
	self.libraryProgress.translatesAutoresizingMaskIntoConstraints = NO;
	[self.libraryProgress setAccessibilityLabel:@"Loading photo"];
	[tray addSubview:self.libraryProgress];
	// Keep thumbnails at their full size while the tray slides open and clips them.
	[NSLayoutConstraint activateConstraints:@[
		[picker_container.heightAnchor constraintEqualToConstant:100],
		[picker_container.bottomAnchor constraintEqualToAnchor:files_button.topAnchor constant:-16],
		[picker_container.leadingAnchor constraintEqualToAnchor:tray.leadingAnchor constant:10],
		[picker_container.trailingAnchor constraintEqualToAnchor:tray.trailingAnchor],
		[picker_view.topAnchor constraintEqualToAnchor:picker_container.topAnchor],
		[picker_view.bottomAnchor constraintEqualToAnchor:picker_container.bottomAnchor],
		[picker_view.leadingAnchor constraintEqualToAnchor:picker_container.leadingAnchor],
		[picker_view.trailingAnchor constraintEqualToAnchor:picker_container.trailingAnchor],
		[files_button.leadingAnchor constraintEqualToAnchor:tray.leadingAnchor constant:10],
		[files_button.bottomAnchor constraintEqualToAnchor:tray.bottomAnchor constant:-6],
		[browse_button.leadingAnchor constraintEqualToAnchor:files_button.trailingAnchor constant:8],
		[browse_button.centerYAnchor constraintEqualToAnchor:files_button.centerYAnchor],
		[browse_button.trailingAnchor constraintLessThanOrEqualToAnchor:tray.trailingAnchor constant:-10],
		[self.libraryStatus.leadingAnchor constraintEqualToAnchor:browse_button.trailingAnchor constant:10],
		[self.libraryStatus.trailingAnchor constraintEqualToAnchor:tray.trailingAnchor constant:-10],
		[self.libraryStatus.centerYAnchor constraintEqualToAnchor:files_button.centerYAnchor],
		[self.libraryStatus.widthAnchor constraintGreaterThanOrEqualToConstant:0],
		[self.libraryStatus.heightAnchor constraintEqualToConstant:14],
		[self.libraryProgress.leadingAnchor constraintEqualToAnchor:browse_button.trailingAnchor constant:10],
		[self.libraryProgress.centerYAnchor constraintEqualToAnchor:files_button.centerYAnchor],
		[self.libraryProgress.widthAnchor constraintEqualToConstant:16],
		[self.libraryProgress.heightAnchor constraintEqualToConstant:16]
	]];
}

- (IBAction) browsePhotoLibrary:(id)sender
{
	NSInteger remaining_slots = 10 - (NSInteger)self.attachedPhotos.count - self.pendingAttachmentSlots;
	if ((remaining_slots <= 0) || self.isSending) {
		self.libraryStatus.stringValue = @"No more photos can be added right now.";
		return;
	}
	PHPickerConfiguration* configuration = [[PHPickerConfiguration alloc] init];
	configuration.filter = [PHPickerFilter imagesFilter];
	configuration.selectionLimit = remaining_slots;
	self.libraryBrowser = [[PHPickerViewController alloc] initWithConfiguration:configuration];
	self.libraryBrowser.delegate = self;
	NSSize browser_size = NSMakeSize(680, 500);
	self.libraryBrowser.preferredContentSize = browser_size;
	[self.libraryBrowser.view setFrameSize:browser_size];
	[self presentViewControllerAsSheet:self.libraryBrowser];
}

- (void) makeRoomForLibraryTray
{
	[self.view layoutSubtreeIfNeeded];
	NSWindow* window = self.view.window;
	if (window.screen == nil) {
		return;
	}
	CGFloat minimum_editor_height = (self.attachedPhotos.count == 0) ? 300 : 200;
	if ((self.textView.enclosingScrollView.frame.size.height >= minimum_editor_height) || (window.styleMask & NSWindowStyleMaskFullScreen)) {
		return;
	}
	NSRect visible_frame = window.screen.visibleFrame;
	NSRect frame = window.frame;
	CGFloat height = MIN(frame.size.height + 100, visible_frame.size.height);
	frame.origin.y = MAX(NSMinY(visible_frame), NSMaxY(frame) - height);
	frame.size.height = height;
	[window setFrame:frame display:YES animate:YES];
}

- (void) picker:(PHPickerViewController *)picker didFinishPicking:(NSArray *)results
{
	if (picker == self.libraryBrowser) {
		[self dismissViewController:picker];
		self.libraryBrowser = nil;
	}
	for (PHPickerResult* result in results) {
		if ([result.itemProvider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) {
			[self enqueueLibraryPhoto:result identifier:result.assetIdentifier];
		}
	}
	[self importNextLibraryPhoto];
}

- (void) enqueueLibraryPhoto:(id)photo identifier:(NSString *)identifier
{
	if (self.isSending || self.hasClosed || (identifier && [self.libraryPendingIdentifiers containsObject:identifier])) {
		return;
	}
	if (self.attachedPhotos.count + self.pendingAttachmentSlots >= 10) {
		self.libraryStatus.stringValue = @"10-photo limit reached";
		return;
	}
	if (identifier) {
		[self.libraryPendingIdentifiers addObject:identifier];
	}
	[self.libraryImportQueue addObject:photo];
	self.pendingAttachmentSlots++;
}

- (void) importNextLibraryPhoto
{
	if (self.libraryImportInProgress || self.hasClosed || (self.libraryImportQueue.count == 0)) {
		return;
	}
	self.libraryImportInProgress = YES;
	self.libraryStatus.stringValue = @"";
	self.libraryStatus.hidden = YES;
	self.libraryProgress.hidden = NO;
	[self.libraryProgress startAnimation:nil];
	if ([self.libraryImportQueue.firstObject isKindOfClass:[PHAsset class]]) {
		PHAsset* asset = self.libraryImportQueue.firstObject;
		PHImageRequestOptions* options = [[PHImageRequestOptions alloc] init];
		options.networkAccessAllowed = YES;
		options.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
		options.version = PHImageRequestOptionsVersionCurrent;
		[[PHImageManager defaultManager] requestImageDataAndOrientationForAsset:asset options:options resultHandler:^(NSData* data, NSString* dataUTI, CGImagePropertyOrientation orientation, NSDictionary* info) {
			NSError* error = info[PHImageErrorKey];
			NSURL* copied_url = nil;
			if (data) {
				UTType* image_type = dataUTI ? [UTType typeWithIdentifier:dataUTI] : nil;
				NSString* extension = image_type.preferredFilenameExtension ?: @"img";
				NSString* filename = [[[NSUUID UUID] UUIDString] stringByAppendingPathExtension:extension];
				NSURL* target = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:filename]];
				if ([data writeToURL:target options:NSDataWritingAtomic error:&error]) {
					copied_url = target;
				}
			}
			RFDispatchMainAsync(^{ [self finishLibraryPhotoImport:copied_url identifier:asset.localIdentifier error:error]; });
		}];
		return;
	}
	PHPickerResult* result = self.libraryImportQueue.firstObject;
	NSItemProvider* provider = result.itemProvider;
	[provider loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier completionHandler:^(NSURL* url, NSError* error) {
		// Provider URLs are only valid during this callback; retain our own copy.
		NSURL* copied_url = nil;
		NSError* import_error = error;
		if (url) {
			NSString* filename = [[[NSUUID UUID] UUIDString] stringByAppendingPathExtension:url.pathExtension];
			NSURL* target = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:filename]];
			if ([[NSFileManager defaultManager] copyItemAtURL:url toURL:target error:&import_error]) {
				copied_url = target;
			}
		}
		RFDispatchMainAsync(^{
			[self finishLibraryPhotoImport:copied_url identifier:result.assetIdentifier error:import_error];
		});
	}];
}

- (void) finishLibraryPhotoImport:(NSURL *)url identifier:(NSString *)identifier error:(NSError *)error
{
	self.pendingAttachmentSlots--;
	[self.libraryImportQueue removeObjectAtIndex:0];
	if (identifier) {
		[self.libraryPendingIdentifiers removeObject:identifier];
	}
	self.libraryImportInProgress = NO;
	if (self.hasClosed || (self.libraryImportQueue.count == 0)) {
		[self.libraryProgress stopAnimation:nil];
		self.libraryProgress.hidden = YES;
		self.libraryStatus.hidden = NO;
	}
	if (self.hasClosed) {
		if (url) {
			[[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
		}
		return;
	}
	NSImage* image = url ? [[NSImage alloc] initWithContentsOfURL:url] : nil;
	if (image.isValid) {
		[self.libraryTemporaryURLs addObject:url];
		[self attachPhotos:@[url]];
		self.libraryStatus.stringValue = @"";
		self.libraryStatus.toolTip = nil;
		[self.view.window makeFirstResponder:self.textView];
	}
	else {
		if (url) {
			[[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
		}
		self.libraryStatus.stringValue = @"Could not load photo. Click to retry.";
		self.libraryStatus.toolTip = error.localizedDescription;
	}
	[self importNextLibraryPhoto];
}

- (IBAction) choosePhotoFiles:(id)sender
{
	if (self.isSending) {
		return;
	}
	NSOpenPanel* panel = [NSOpenPanel openPanel];
	panel.allowedContentTypes = self.isEditingExistingPost ? @[ UTTypeImage ] : @[ UTTypeImage, UTTypeMovie ];
	panel.allowsMultipleSelection = NO;
	
	[panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse result) {
		if (result == NSModalResponseOK) {
			NSArray* urls = panel.URLs;
			[self attachPhotos:urls];
		}
		
		[self becomeFirstResponder];
	}];
}

- (void) textDidChange:(NSNotification *)notification
{
	[self updateRemainingChars];

	if (!self.isReply && ([self currentProcessedMarkup].length > [self maxCharsForCurrentText])) {
		if (!self.isReply) {
			self.isShowingTitle = YES;
		}
	}

	[self updateTitleHeader];
	[self updateEditedState];
	[self updateGenerateEnabled];
}

- (void) summaryAccountDidChange:(NSNotification *)notification
{
	if ([notification.name isEqualToString:kSwitchAccountNotification]) {
		[self stopGeneratingSummary];
		// The timeline sets the default account during the same notification.
		RFDispatchMainAsync(^{
			[self summaryTextDidChange:nil];
		});
	}
	else {
		[self summaryTextDidChange:nil];
	}
}

- (void) summaryTextDidChange:(NSNotification *)notification
{
	BOOL is_using_ai = [RFSettings boolForKey:kIsUsingAI];
	if (!is_using_ai || self.summaryTextView.string.length > 0) {
		[self stopGeneratingSummary];
		self.generateSummaryButton.hidden = YES;
		self.summaryTextHeightConstraint.constant = 60;
	}
	else {
		self.generateSummaryButton.hidden = NO;
		self.summaryTextHeightConstraint.constant = 38;
		[self updateGenerateEnabled];
	}

	if (notification != nil) {
		[self updateEditedState];
	}
}

- (IBAction) titleFieldDidChange:(id)sender
{
	[self updateRemainingChars];
	[self updateEditedState];
}

- (void) attachFilesNotification:(NSNotification *)notification
{
	if (self.isSending || self.hasClosed) {
		return;
	}
	NSArray* paths = [notification.userInfo objectForKey:kAttachFilesPathsKey];
	NSMutableArray* urls = [NSMutableArray array];
	for (NSString* filepath in paths) {
		NSURL* url = [NSURL fileURLWithPath:filepath];
		if (url != nil) {
			[urls addObject:url];
		}
	}
	if (![self validatePhotoURLsForAttachment:urls]) {
		return;
	}

	if ([urls count] > 0) {
		BOOL too_many_photos = NO;
		NSInteger remaining_slots = 10 - self.attachedPhotos.count - self.pendingAttachmentSlots;
		if (remaining_slots < 0) {
			remaining_slots = 0;
		}
		if ((NSInteger)urls.count > remaining_slots) {
			too_many_photos = YES;
			if (remaining_slots > 0) {
				urls = [[urls subarrayWithRange:NSMakeRange(0, remaining_slots)] mutableCopy];
			}
			else {
				[urls removeAllObjects];
			}
		}

		if ([urls count] == 0) {
			if (too_many_photos) {
				[NSAlert rf_showOneButtonAlert:@"Only 10 Items Added" message:@"The first 10 items were added to your post." button:@"OK" completionHandler:NULL];
			}
			return;
		}

		BOOL should_show_progress = !self.isSending;
		BOOL has_video = [self hasVideoURLs:urls];
		if (should_show_progress) {
			[self startProgressAnimation];
		}

		self.pendingAttachmentSlots += (NSInteger)urls.count;
		NSArray* attach_urls = [urls copy];
		dispatch_time_t attachment_delay = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kAttachmentProgressDelay * NSEC_PER_SEC));
		dispatch_after(attachment_delay, dispatch_get_main_queue(), ^{
			[self attachPhotos:attach_urls];

			self.pendingAttachmentSlots -= (NSInteger)attach_urls.count;
			if (self.pendingAttachmentSlots < 0) {
				self.pendingAttachmentSlots = 0;
			}

			if (should_show_progress && !has_video) {
				[self stopProgressAnimation];
			}

			if (too_many_photos) {
				[NSAlert rf_showOneButtonAlert:@"Only 10 Items Added" message:@"The first 10 items were added to your post." button:@"OK" completionHandler:NULL];
			}
		});
	}
}

- (void) updatedBlogNotification:(NSNotification *)notification
{
	self.photoButton.hidden = ![self canAttachPhotos];
	[self setupBlogName];
	[self downloadCategories];
	[self downloadBlogs];
	[self serverAutosaveContentDidChange];
}

- (void) categoryWasRenamedNotification:(NSNotification *)notification
{
	NSString* destination_uid = notification.userInfo[kCategoryWasRenamedDestinationKey];
	if (destination_uid.length > 0 && ![destination_uid isEqualToString:[self currentDestinationUID]]) {
		return;
	}

	NSString* old_name = notification.userInfo[kCategoryWasRenamedOldNameKey];
	NSString* new_name = notification.userInfo[kCategoryWasRenamedNewNameKey];
	if (old_name.length == 0 || new_name.length == 0 || [old_name isEqualToString:new_name]) {
		return;
	}

	NSArray* updated_categories = [self categoriesByReplacingCategoryName:old_name withName:new_name inCategories:self.categories];
	NSArray* updated_selected = [self categoriesByReplacingCategoryName:old_name withName:new_name inCategories:self.selectedCategories];
	BOOL did_update_initial = [self.initialCategoryName isEqualToString:old_name];
	BOOL did_update_categories = (updated_categories != nil);
	BOOL did_update_selected = (updated_selected != nil);
	if (did_update_initial) {
		self.initialCategoryName = new_name;
	}
	if (did_update_categories) {
		self.categories = updated_categories;
	}
	if (did_update_selected) {
		self.selectedCategories = updated_selected;
	}

	if (did_update_initial || did_update_categories || did_update_selected) {
		[self.categoriesCollectionView reloadData];
		[self updateCategoriesPane];
		[self updateEditedState];
	}
}

- (NSArray *) categoriesByReplacingCategoryName:(NSString *)oldName withName:(NSString *)newName inCategories:(NSArray *)categories
{
	NSMutableArray* updated_categories = [NSMutableArray arrayWithCapacity:categories.count];
	BOOL did_update = NO;

	for (NSString* category_name in categories) {
		if ([category_name isEqualToString:oldName]) {
			[updated_categories addObject:newName];
			did_update = YES;
		}
		else {
			[updated_categories addObject:category_name];
		}
	}

	if (did_update) {
		return updated_categories;
	}
	else {
		return nil;
	}
}

- (NSString *) currentDestinationUID
{
	if (self.boundDestinationUID.length > 0) {
		return self.boundDestinationUID;
	}

	NSString* destination_uid = [RFSettings stringForKey:kCurrentDestinationUID];
	if (destination_uid == nil) {
		destination_uid = @"";
	}

	return destination_uid;
}

- (NSString *) currentDestinationName
{
	if (self.boundDestinationUID.length > 0) {
		NSArray* destinations = self.destinations.count > 0 ? self.destinations : [RFBlogsController cachedDestinations];
		for (NSDictionary* destination in destinations) {
			if ([destination[@"uid"] isEqualToString:self.boundDestinationUID]) {
				return destination[@"name"];
			}
		}

		NSURL* url = [NSURL URLWithString:self.boundDestinationUID];
		return url.host ?: self.boundDestinationUID;
	}

	return [RFSettings stringForKey:kCurrentDestinationName];
}

- (void) removeAttachedPhotoNotification:(NSNotification *)notification
{
	if (notification.object != self.altController || self.altController == nil) {
		return;
	}
	NSUInteger index = [self.attachedPhotos indexOfObjectIdenticalTo:self.altController.photo];
	if (index != NSNotFound) {
		[self removePhotoAtIndex:[NSIndexPath indexPathForItem:index inSection:0]];
	}
}

- (void) handleAutoCompleteNotification:(NSNotification *)notification
{
	if (self.textView.hasMarkedText) {
		return;
	}

	NSDictionary* dictionary = [notification.userInfo objectForKey:kFoundUserAutoCompleteInfoKey];
	NSArray* array = dictionary[@"array"];
	self.activeReplacementString = dictionary[@"string"];

	if (!array.count)
	{
		if (self.activeReplacementString.length > 3)
		{
			NSString* cleanUserName = self.activeReplacementString;
			if ([cleanUserName uuStartsWithSubstring:@"@"])
			{
				cleanUserName = [cleanUserName substringFromIndex:1];
			}
							   
			NSString* path = [NSString stringWithFormat:@"/users/search?q=%@", cleanUserName];
			RFClient* client = [[RFClient alloc] initWithPath:path];
			[client getWithQueryArguments:nil completion:^(UUHttpResponse* response) {
				if (response.parsedResponse && [response.parsedResponse isKindOfClass:[NSArray class]]) {
					NSMutableArray* matchingUsernames = [NSMutableArray array];
					NSArray* array = response.parsedResponse;
					for (NSDictionary* userDictionary in array) {
						NSString* userName = userDictionary[@"username"];
						[matchingUsernames addObject:userName];
					}
										
					NSDictionary* dictionary = @{ @"string" : self.activeReplacementString, @"array" : matchingUsernames };
					dispatch_async(dispatch_get_main_queue(), ^{
						[[NSNotificationCenter defaultCenter] postNotificationName:kFoundUserAutoCompleteNotification object:self.textView userInfo:@{ kFoundUserAutoCompleteInfoKey: dictionary }];
					});
				}
			}];
		}
	}

	@synchronized(self.autoCompleteData)
	{
		[self.autoCompleteData removeAllObjects];
		self.autoCompleteData = [NSMutableArray array];
						   
		NSUInteger count = array.count;
						   
		for (NSUInteger i = 0; i < count; i++)
		{
			NSString* username = [array objectAtIndex:i];
			NSMutableDictionary* userDictionary = [NSMutableDictionary dictionaryWithDictionary:@{ 	@"username" : username } ];
				
			[self.autoCompleteData addObject:userDictionary];
		}
	}
	
	[self.textView complete:self];
}

- (void) resetAutoCompleteNotification:(NSNotification *)notification
{
	@synchronized(self.autoCompleteData) {
		// clear some data
		[self.autoCompleteData removeAllObjects];
		self.activeReplacementString = @"";
		self.resettingAutoComplete = YES;
		
		// wait a second and then allow auto-complete again
		[NSTimer scheduledTimerWithTimeInterval:1.0 repeats:NO block:^(NSTimer* _Nonnull timer) {
			self.resettingAutoComplete = NO;
		}];
	}
}

- (void) postingCheckboxChangedNotification:(NSNotification *)notification
{
	NSCollectionViewItem* item = notification.object;
	if (![item isKindOfClass:[NSCollectionViewItem class]] || ((item.collectionView != self.categoriesCollectionView) && (item.collectionView != self.crosspostCollectionView))) {
		return;
	}

	if ([item isKindOfClass:[RFCategoryCell class]]) {
		RFCategoryCell* category_item = (RFCategoryCell *)item;
		NSString* category_name = category_item.categoryCheckbox.title;
		NSMutableArray* selected_categories = [self.selectedCategories mutableCopy] ?: [NSMutableArray array];
		if (category_item.categoryCheckbox.state == NSControlStateValueOn) {
			if (![selected_categories containsObject:category_name]) {
				[selected_categories addObject:category_name];
			}
		}
		else {
			[selected_categories removeObject:category_name];
		}
		self.selectedCategories = [selected_categories copy];
	}
	else if ([item isKindOfClass:[MBCrosspostCell class]]) {
		MBCrosspostCell* crosspost_item = (MBCrosspostCell *)item;
		NSString* service_uid = crosspost_item.uid;
		NSMutableArray* selected_uids = [self.selectedCrosspostUIDs mutableCopy] ?: [NSMutableArray array];
		if (crosspost_item.nameCheckbox.state == NSControlStateValueOn) {
			if (![selected_uids containsObject:service_uid]) {
				[selected_uids addObject:service_uid];
			}
		}
		else {
			[selected_uids removeObject:service_uid];
		}
		self.selectedCrosspostUIDs = [selected_uids copy];
	}

	[self updateEditedState];
}

- (NSArray<NSString *> *)textView:(NSTextView *)textView completions:(NSArray<NSString *> *)words forPartialWordRange:(NSRange)charRange indexOfSelectedItem:(nullable NSInteger *)index
{
	if (self.resettingAutoComplete) {
		return nil;
	}
	
	if (self.autoCompleteData.count > 0) {
		NSMutableArray* array = [NSMutableArray array];
		for (NSDictionary* dictionary in self.autoCompleteData)
		{
			NSString* username = dictionary[@"username"];
			[array addObject:username];
		}
		
		return array;
	}
	
	return nil;
}

- (NSArray<NSTextCheckingResult *> *) textView:(NSTextView *)view didCheckTextInRange:(NSRange)range types:(NSTextCheckingTypes)checkingTypes options:(NSDictionary<NSTextCheckingOptionKey, id> *)options results:(NSArray<NSTextCheckingResult *> *)results orthography:(NSOrthography *)orthography wordCount:(NSInteger)wordCount
{
	NSArray* okay_words = @[ @"img", @"blockquote", @"quoteback" ];
	
	NSMutableArray* new_results = [results mutableCopy];
	for (NSTextCheckingResult* result in results) {
		if (result.resultType == NSTextCheckingTypeSpelling) {
			NSString* misspelled_word = [[self currentText] substringWithRange:result.range];
			if ([okay_words containsObject:misspelled_word]) {
				[new_results removeObject:result];
			}
		}
	}
	
	return new_results;
}

#pragma mark -

- (NSInteger) collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section
{
	if (collectionView == self.photosCollectionView) {
		return self.attachedPhotos.count;
	}
	else if (collectionView == self.crosspostCollectionView) {
		return self.crosspostServices.count;
	}
	else {
		return [self displayedCategories].count;
	}
}

- (NSCollectionViewItem *) collectionView:(NSCollectionView *)collectionView itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath
{
	if (collectionView == self.photosCollectionView) {
		RFPhoto* photo = [self.attachedPhotos objectAtIndex:indexPath.item];
		
		RFPhotoCell* item = (RFPhotoCell *)[collectionView makeItemWithIdentifier:kPhotoCellIdentifier forIndexPath:indexPath];
		[item disableMenu];
		// The Uploads selection overlay has its own menu/notification behavior.
		item.selectionOverlayView.hidden = YES;
		NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Attached Photo"];
		NSMenuItem* edit_item = [menu addItemWithTitle:@"Edit Description" action:@selector(editAttachedPhotoAccessibilityText:) keyEquivalent:@""];
		edit_item.target = self;
		edit_item.representedObject = photo;
		NSMenuItem* remove_item = [menu addItemWithTitle:@"Remove" action:@selector(removeAttachedPhoto:) keyEquivalent:@""];
		remove_item.target = self;
		remove_item.representedObject = photo;
		item.view.menu = menu;
		item.thumbnailImageView.menu = menu;
		item.iconView.menu = menu;
		item.view.wantsLayer = YES;
		item.view.layer.cornerRadius = 4;
		item.view.layer.masksToBounds = YES;

		if (photo.thumbnailImage != nil) {
			item.thumbnailImageView.image = photo.thumbnailImage;
			item.progressSpinner.hidden = NO;
		}
		else {
			item.progressSpinner.hidden = NO;
			[item.progressSpinner startAnimation:nil];

			if (photo.isVideo) {
				item.thumbnailImageView.image = nil;
				return item;
			}

			// download thumbnail
			RFClient* client = [[RFClient alloc] initWithURL:photo.publishedURL];
			[client getWithCompletion:^(UUHttpResponse* response) {
				RFDispatchMainAsync (^{
					NSIndexPath* current_index_path = [collectionView indexPathForItem:item];
					BOOL is_current_photo = [current_index_path isEqual:indexPath] && (indexPath.item < self.attachedPhotos.count) && ([self.attachedPhotos objectAtIndex:indexPath.item] == photo);
					if (is_current_photo) {
						[item.progressSpinner stopAnimation:nil];
					}
					if (response.httpError == nil) {
						NSImage* img = [[NSImage alloc] initWithData:[response rawResponse]];
						photo.thumbnailImage = img;
						if (is_current_photo) {
							item.thumbnailImageView.image = img;
						}
					}
				});
			}];
		}
		
		return item;
	}
	else if (collectionView == self.crosspostCollectionView) {
		NSDictionary* info = [self.crosspostServices objectAtIndex:indexPath.item];
		NSString* service_uid = info[@"uid"];
		NSString* service_name = info[@"name"];

		MBCrosspostCell* item = (MBCrosspostCell *)[collectionView makeItemWithIdentifier:kCrosspostCellIdentifier forIndexPath:indexPath];
		item.uid = service_uid;
		item.nameCheckbox.title = service_name;
		item.nameCheckbox.state = [self.selectedCrosspostUIDs containsObject:service_uid];

		return item;
	}
	else {
		NSString* category_name = [[self displayedCategories] objectAtIndex:indexPath.item];

		RFCategoryCell* item = (RFCategoryCell *)[collectionView makeItemWithIdentifier:kCategoryCellIdentifier forIndexPath:indexPath];
		item.categoryCheckbox.title = category_name;
		item.categoryCheckbox.state = [self.selectedCategories containsObject:category_name];
		
		return item;
	}
}

- (void) collectionView:(NSCollectionView *)collectionView didSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)indexPaths
{
	if (collectionView == self.photosCollectionView) {
		NSIndexPath* index_path = [indexPaths anyObject];
		NSEvent* event = NSApp.currentEvent;
		BOOL context_click = event.type == NSEventTypeRightMouseDown || event.type == NSEventTypeRightMouseUp || (event.modifierFlags & NSEventModifierFlagControl);
		if (!context_click) {
			[self performSelector:@selector(clickedPhotoAtIndex:) withObject:index_path afterDelay:0.1];
		}
		[collectionView deselectAll:nil];
	}
}

- (NSSize) collectionView:(NSCollectionView *)collectionView layout:(NSCollectionViewLayout *)collectionViewLayout sizeForItemAtIndexPath:(NSIndexPath *)indexPath
{
	NSSize cell_size;
	
	if (collectionView == self.photosCollectionView) {
		cell_size.width = 100;
		cell_size.height = 100;
	}
	else if (collectionView == self.crosspostCollectionView) {
		NSDictionary* info = [self.crosspostServices objectAtIndex:indexPath.item];
		NSString* name = info[@"name"] ?: @"";
		cell_size.width = [self widthForCheckboxTitle:name];
		cell_size.height = 30;
	}
	else {
		NSString* name = [[self displayedCategories] objectAtIndex:indexPath.item];
		cell_size.width = [self widthForCheckboxTitle:name];
		cell_size.height = 30;
	}
	
	return cell_size;
}

#pragma mark -

- (BOOL) hasSnippetsBlog
{
	return [RFSettings boolForKey:kHasSnippetsBlog];
}

- (NSArray *) displayedCategories
{
	if (self.initialCategoryName.length > 0) {
		return @[ self.initialCategoryName ];
	}
	else {
		return self.categories;
	}
}

- (void) resetInitialCategoryDisplay
{
	self.initialCategoryName = nil;
	[self.categoriesCollectionView reloadData];
}

- (BOOL) hasMicropubBlog
{
	return ([RFSettings stringForKey:kExternalMicropubMe] != nil);
}

- (BOOL) prefersExternalBlog
{
	return [RFSettings boolForKey:kExternalBlogIsPreferred];
}

- (NSString *) currentTitle
{
	if (self.titleField.alphaValue > 0.0) {
		return self.titleField.stringValue;
	}
	else {
		return @"";
	}
}

- (NSString *) currentText
{
	return self.textStorage.string;
}

#pragma mark -

- (void) startServerAutosaveWithStatusHandler:(void (^)(NSString* status))handler
{
	[self.serverAutosaveTimer invalidate];
	self.serverAutosaveTimer = nil;
	self.serverAutosaveStatusHandler = handler;
	self.serverAutosaveStarted = YES;
	self.serverAutosaveStopped = NO;
	self.serverAutosaveTerminalFailure = NO;
	self.serverAutosaveHasShownStatus = NO;
	if (self.editingPost.isDraft && (self.boundDestinationUID.length == 0)) {
		self.boundDestinationUID = [RFSettings stringForKey:kCurrentDestinationUID];
		[self setupBlogName];
	}
	self.savedEditorFingerprint = [self currentServerAutosaveFingerprint];

	if (self.editingPost && self.editingPost.isDraft && (self.editingPost.postID.integerValue > 0)) {
		self.serverAutosaveSiteID = [self currentServerAutosaveSiteID];
		self.serverAutosaveSavedFingerprint = self.savedEditorFingerprint;
	}
	else {
		self.serverAutosaveSavedFingerprint = nil;
	}

	[self serverAutosaveContentDidChange];
}

- (void) stopServerAutosave
{
	self.serverAutosaveStopped = YES;
	self.serverAutosaveStarted = NO;
	self.serverAutosaveStatusHandler = nil;
	self.pendingManualAction = nil;
	[self.serverAutosaveTimer invalidate];
	self.serverAutosaveTimer = nil;
}

- (NSString *) currentServerAutosaveSiteID
{
	NSString* site_value = [self currentDestinationUID];
	if (site_value.length == 0) {
		site_value = [RFSettings stringForKey:kAccountDefaultSite];
	}
	if (site_value.length == 0) {
		return nil;
	}

	NSString* url_s = site_value;
	if (![url_s containsString:@"://"]) {
		url_s = [@"https://" stringByAppendingString:url_s];
	}
	NSURL* url = [NSURL URLWithString:url_s];
	return url.host.lowercaseString;
}

- (NSDictionary *) currentServerAutosavePayload
{
	// Text storage can expose a live string. Keep request snapshots immutable.
	return @{
		@"title": [[self currentTitle] copy] ?: @"",
		@"text": [[self currentText] copy] ?: @"",
		@"summary": [self.summaryTextView.string copy] ?: @"",
		@"categories": [self.selectedCategories copy] ?: @[],
		@"crosspost_services": [self.selectedCrosspostUIDs copy] ?: @[],
		@"attachment_count": @(self.attachedPhotos.count)
	};
}

- (NSString *) serverAutosaveFingerprintForPayload:(NSDictionary *)payload siteID:(NSString *)siteID
{
	NSArray* values = @[
		siteID ?: @"",
		payload[@"title"] ?: @"",
		payload[@"text"] ?: @"",
		payload[@"summary"] ?: @"",
		payload[@"categories"] ?: @[],
		payload[@"crosspost_services"] ?: @[],
		payload[@"attachment_count"] ?: @0
	];
	NSData* data = [NSJSONSerialization dataWithJSONObject:values options:0 error:NULL];
	return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

- (NSString *) currentServerAutosaveFingerprint
{
	NSString* site_id = self.serverAutosaveSiteID ?: [self currentServerAutosaveSiteID];
	return [self serverAutosaveFingerprintForPayload:[self currentServerAutosavePayload] siteID:site_id];
}

- (NSUInteger) serverAutosaveCharacterCountForText:(NSString *)text
{
	return [text lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / 4;
}

- (BOOL) canPerformServerAutosave
{
	if (!self.serverAutosaveStarted || self.serverAutosaveStopped || self.serverAutosavePausedForManualAction || self.serverAutosaveTerminalFailure) {
		return NO;
	}
	if (![self hasSnippetsBlog] || [self prefersExternalBlog] || self.isReply || [self isPage]) {
		return NO;
	}
	if (self.editingPost && !self.editingPost.isDraft) {
		return NO;
	}
	if (self.attachedPhotos.count > 0 || self.pendingSavedMediaURLs.count > 0) {
		return NO;
	}

	NSString* site_id = [self currentServerAutosaveSiteID];
	if (site_id.length == 0) {
		return NO;
	}
	if (self.serverAutosaveSiteID.length > 0 && ![self.serverAutosaveSiteID isEqualToString:site_id]) {
		return NO;
	}

	NSString* text = [self currentText];
	if ([text hasPrefix:@"@"]) {
		return NO;
	}

	NSInteger draft_id = self.editingPost.postID.integerValue;
	if (self.editingPost) {
		return self.editingPost.isDraft && (draft_id > 0);
	}
	else {
		return [self serverAutosaveCharacterCountForText:text] > 300;
	}
}

- (void) serverAutosaveContentDidChange
{
	if (!self.serverAutosaveStarted || self.serverAutosaveStopped) {
		return;
	}

	[self.serverAutosaveTimer invalidate];
	self.serverAutosaveTimer = nil;

	if (![self canPerformServerAutosave]) {
		if ((self.attachedPhotos.count > 0) || [[self currentText] hasPrefix:@"@"]) {
			if (self.serverAutosaveStatusHandler) {
				self.serverAutosaveStatusHandler(nil);
			}
		}
		return;
	}

	NSString* fingerprint = [self currentServerAutosaveFingerprint];
	if ([fingerprint isEqualToString:self.serverAutosaveSavedFingerprint] || [fingerprint isEqualToString:self.serverAutosaveFailedFingerprint]) {
		return;
	}
	if (self.serverAutosaveRequestInFlight) {
		return;
	}

	NSTimeInterval delay = kServerAutosaveDelay;
	if (self.editingPost.postID.integerValue > 0 && self.serverAutosaveLastSavedAt) {
		NSTimeInterval elapsed = -[self.serverAutosaveLastSavedAt timeIntervalSinceNow];
		NSTimeInterval remaining = kServerAutosaveMinimumInterval - elapsed;
		if (remaining > delay) {
			delay = remaining;
		}
	}
	[self scheduleServerAutosaveAfterDelay:delay];
}

- (void) scheduleServerAutosaveAfterDelay:(NSTimeInterval)delay
{
	[self.serverAutosaveTimer invalidate];
	__weak RFPostController* weak_self = self;
	self.serverAutosaveTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(delay, 0.0) repeats:NO block:^(NSTimer* timer) {
		RFPostController* strong_self = weak_self;
		strong_self.serverAutosaveTimer = nil;
		[strong_self performServerAutosave];
	}];
}

- (NSString *) serverAutosaveStatusForDate:(NSDate *)date
{
	NSDateFormatter* formatter = [[NSDateFormatter alloc] init];
	formatter.dateStyle = NSDateFormatterNoStyle;
	formatter.timeStyle = NSDateFormatterShortStyle;
	NSString* time_s = [formatter stringFromDate:date];
	return [NSString stringWithFormat:@"Draft saved: %@", time_s];
}

- (void) performServerAutosave
{
	if (self.serverAutosaveRequestInFlight || ![self canPerformServerAutosave]) {
		return;
	}

	NSString* site_id = self.serverAutosaveSiteID ?: [self currentServerAutosaveSiteID];
	NSString* destination_uid = [self currentDestinationUID];
	NSDictionary* payload = [self currentServerAutosavePayload];
	NSString* fingerprint = [self serverAutosaveFingerprintForPayload:payload siteID:site_id];
	if ([fingerprint isEqualToString:self.serverAutosaveSavedFingerprint]) {
		return;
	}

	NSInteger draft_id = self.editingPost.postID.integerValue;
	NSDictionary* args = @{
		@"id": @(draft_id),
		@"site_id": site_id,
		@"title": payload[@"title"],
		@"text": payload[@"text"],
		@"summary": payload[@"summary"],
		@"categories[]": payload[@"categories"],
		@"crosspost_services[]": payload[@"crosspost_services"]
	};

	self.serverAutosaveRequestInFlight = YES;
	RFClient* client = [[RFClient alloc] initWithPath:@"/pages/autosave"];
	[client postWithParams:args completion:^(UUHttpResponse* response) {
		RFDispatchMainAsync(^{
			self.serverAutosaveRequestInFlight = NO;
			if (self.serverAutosaveStopped) {
				return;
			}

			NSDictionary* info = nil;
			if ([response.parsedResponse isKindOfClass:[NSDictionary class]]) {
				info = response.parsedResponse;
			}
			NSInteger saved_id = [info[@"id"] integerValue];
			NSString* update_url = info[@"update_url"];
			BOOL did_save = (response.httpError == nil) && (saved_id > 0) && [update_url isKindOfClass:[NSString class]] && (update_url.length > 0);

			if (did_save) {
				BOOL created_new_draft = (self.editingPost == nil);
				if (self.editingPost == nil) {
					self.editingPost = [[RFPost alloc] init];
				}
				self.editingPost.postID = @(saved_id);
				self.editingPost.url = update_url;
				self.editingPost.isDraft = YES;
				self.editingPost.title = payload[@"title"];
				self.editingPost.text = payload[@"text"];
				self.editingPost.summary = payload[@"summary"];
				self.editingPost.categories = payload[@"categories"];
				self.editingPost.syndication = payload[@"crosspost_services"];
				self.boundDestinationUID = destination_uid;
				self.serverAutosaveSiteID = site_id;
				self.serverAutosaveSavedFingerprint = fingerprint;
				self.savedEditorFingerprint = fingerprint;
				self.serverAutosaveFailedFingerprint = nil;
				self.serverAutosaveTerminalFailure = NO;

				NSDate* saved_at = [NSDate date];
				NSString* saved_at_s = info[@"saved_at"];
				if ([saved_at_s isKindOfClass:[NSString class]]) {
					NSDate* server_date = [NSDate uuDateFromRfc3339String:saved_at_s];
					if (server_date) {
						saved_at = server_date;
					}
				}
				self.serverAutosaveLastSavedAt = [NSDate date];
				if ([[self currentServerAutosaveFingerprint] isEqualToString:fingerprint]) {
					self.view.window.documentEdited = NO;
				}
				if (self.serverAutosaveStatusHandler) {
					self.serverAutosaveHasShownStatus = YES;
					self.serverAutosaveStatusHandler([self serverAutosaveStatusForDate:saved_at]);
				}
				if (created_new_draft) {
					[self setupBlogName];
					[[NSNotificationCenter defaultCenter] postNotificationName:kAutosavedDraftDidCreateNotification object:self];
				}
				else {
					NSDictionary* user_info = @{ kAutosavedDraftPostIDKey: self.editingPost.postID };
					[[NSNotificationCenter defaultCenter] postNotificationName:kAutosavedDraftDidUpdateNotification object:self userInfo:user_info];
				}
			}
			else {
				NSInteger status_code = response.httpResponse.statusCode;
				self.serverAutosaveTerminalFailure = (status_code == 404) || (status_code == 409);
				if (status_code == 422) {
					self.serverAutosaveFailedFingerprint = fingerprint;
				}
			}

			void (^manual_action)(void) = self.pendingManualAction;
			self.pendingManualAction = nil;
			if (manual_action) {
				manual_action();
			}
			else if (did_save) {
				[self serverAutosaveContentDidChange];
			}
			else if (!self.serverAutosaveTerminalFailure && (response.httpResponse.statusCode != 422)) {
				[self scheduleServerAutosaveAfterDelay:kServerAutosaveMinimumInterval];
			}
		});
	}];
}

- (void) performManualActionAfterAutosave:(void (^)(void))action
{
	// A successful save may still be waiting for its generated photo HTML.
	// Reconcile that save before sending another update with the same photos.
	if (self.pendingSavedMediaURLs.count > 0) {
		[self refreshSavedDraftMediaWithCompletion:^{
			self.isSending = YES;
			[self performManualActionAfterAutosave:action];
		}];
		return;
	}

	self.serverAutosavePausedForManualAction = YES;
	[self.serverAutosaveTimer invalidate];
	self.serverAutosaveTimer = nil;
	if (self.serverAutosaveRequestInFlight) {
		self.pendingManualAction = action;
	}
	else {
		action();
	}
}

- (void) resumeServerAutosaveAfterManualAction
{
	if (self.serverAutosaveStopped) {
		return;
	}
	self.serverAutosavePausedForManualAction = NO;
	[self serverAutosaveContentDidChange];
}

- (NSString *) currentProcessedMarkup
{
	NSError* error = nil;
	NSString* html = [MMMarkdown HTMLStringWithMarkdown:[self currentText] extensions:MMMarkdownExtensionsFencedCodeBlocks|MMMarkdownExtensionsTables error:&error];
	if (html.length > 0) {
		// Markdown processor adds a return at the end
		html = [html substringToIndex:html.length - 1];
		html = [html stringByReplacingOccurrencesOfString:@"</p>\n<p>" withString:@"</p>\n\n<p>"];
	}
	
	return [html rf_stripHTML];
}

- (NSString *) currentHTML
{
	NSError* error = nil;
	NSString* html = [MMMarkdown HTMLStringWithMarkdown:[self currentText] extensions:MMMarkdownExtensionsFencedCodeBlocks|MMMarkdownExtensionsTables error:&error];
	return html;
}

- (NSInteger) maxCharsForCurrentText
{
	NSString* s = [self currentHTML];
	if ([s containsString:@"<blockquote"]) {
		return kMaxCharsBlockquote;
	}
	else {
		return kMaxCharsDefault;
	}
}

- (NSString *) currentStatus
{
	if (self.isDraft) {
		return @"draft";
	}
	else {
		return @"published";
	}
}

#pragma mark -

- (BOOL) checkVideoFile:(NSURL *)fileURL
{
	BOOL is_ok = YES;

	if ([self hasSnippetsBlog] && ![self prefersExternalBlog]) {
		for (NSDictionary* info in self.destinations) {
			NSString* hostname = [RFSettings stringForKey:kCurrentDestinationName];
			if (hostname && [hostname isEqualToString:[info objectForKey:@"name"]]) {
				is_ok = [[info objectForKey:@"microblog-audio"] boolValue];
				if (!is_ok) {
					NSString* msg = @"Video upload requires Micro.blog Premium ($10/month). Upgrade your hosting to support podcasting and video hosting.";
					[NSAlert rf_showTwoButtonAlert:@"Upgrade Subscription" message:msg okButton:@"Learn More" cancelButton:@"Cancel" completionHandler:^(NSModalResponse returnCode) {
						if (returnCode == 1000) {
							[[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://micro.blog/new/audio"]];
						}
					}];
				}
				
				break;
			}
		}
	}
	
	NSDictionary* file_info = [[NSFileManager defaultManager] attributesOfItemAtPath:fileURL.path error:NULL];
	NSNumber* file_size = [file_info objectForKey:NSFileSize];
	if ([file_size integerValue] > 75000000) { // 75 MB
		NSString* msg = @"Micro.blog is designed for short videos. File uploads should be 75 MB or less. (Usually about 4 minutes of video.)";
		[NSAlert rf_showOneButtonAlert:@"Video Can't Be Uploaded" message:msg button:@"OK" completionHandler:NULL];
		is_ok = NO;
	}

	return is_ok;
}

- (void) showBlogsMenu
{
	if ([RFSettings boolForKey:kExternalBlogIsPreferred] || (self.boundDestinationUID.length > 0)) {
		return;
	}

	NSMenu* menu = [RFBlogsController blogsMenuWithTarget:[RFBlogsController class] action:@selector(selectDestinationMenuItem:)];
	if (menu.numberOfItems == 0) {
		return;
	}

	NSRect anchor_rect = self.blognameField.bounds;
	if ([self.blognameField isKindOfClass:[RFHostnameField class]]) {
		anchor_rect = [(RFHostnameField*) self.blognameField hostnameRect];
	}

	NSPoint menu_point = NSMakePoint(NSMinX(anchor_rect), NSMinY(anchor_rect));
	[menu popUpMenuPositioningItem:nil atLocation:menu_point inView:self.blognameField];
}

#pragma mark -

- (IBAction) applyFormatBold:(id)sender
{
	[self replaceSelectionBySurrounding:@[ @"**", @"**" ]];
}

- (IBAction) applyFormatItalic:(id)sender
{
	[self replaceSelectionBySurrounding:@[ @"_", @"_" ]];
}

- (IBAction) applyFormatLink:(id)sender
{
	NSRange r = self.textView.selectedRange;
	if (r.length == 0) {
		[self replaceSelectionBySurrounding:@[ @"[]()" ]];
		r = self.textView.selectedRange;
		r.location = r.location - 3;
		self.textView.selectedRange = r;
	}
	else {
		[self replaceSelectionBySurrounding:@[ @"[", @"]()" ]];

		NSInteger markdown_length = [@"[]()" length];
		r.location = r.location + r.length + markdown_length - 1;
		r.length = 0;
		self.textView.selectedRange = r;
	}
}

- (void) replaceSelectionBySurrounding:(NSArray *)markup
{
	NSRange r = self.textView.selectedRange;
	if (r.length == 0) {
		[self.textView replaceCharactersInRange:r withString:[markup firstObject]];
		r.location = r.location + [markup.firstObject length];
		self.textView.selectedRange = r;
	}
	else {
		NSString* s = [[self currentText] substringWithRange:r];
		NSString* new_s = [NSString stringWithFormat:@"%@%@%@", [markup firstObject], s, [markup lastObject]];
		[self.textView replaceCharactersInRange:r withString:new_s];

		NSInteger markdown_length = [[markup componentsJoinedByString:@""] length];
		r.location = r.location + r.length + markdown_length;
		r.length = 0;
		self.textView.selectedRange = r;
	}
}

- (IBAction) sendPost:(id)sender
{
	// check if there's anything to send
	NSString* s = [self currentText];
	if ((s.length == 0) && (self.attachedPhotos.count == 0)) {
		return;
	}

	if (![self validateReadyToUploadPost]) {
		return;
	}

	if (!self.isSending) {
		// post button always publishes
		self.isDraft = NO;
		self.isSending = YES;
		[self performManualActionAfterAutosave:^{
			self.view.window.documentEdited = NO;
			[self uploadPost];
		}];
	}
}

- (IBAction) save:(id)sender
{
	NSString* s = [self currentText];
	if ((s.length == 0) && (self.attachedPhotos.count == 0)) {
		return;
	}

	if (![self validateReadyToUploadPost]) {
		return;
	}

	if (!self.isSending) {
		// cmd-S saves to server
		self.isDraft = YES;
		self.isSending = YES;
		[self performManualActionAfterAutosave:^{
			self.view.window.documentEdited = NO;
			[self uploadPost];
		}];
	}
}

- (IBAction) schedulePost:(id)sender
{
	NSString* s = [self currentText];
	if ((s.length == 0) && (self.attachedPhotos.count == 0)) {
		return;
	}

	if (![self validateReadyToUploadPost]) {
		return;
	}
	if (self.isSending) {
		return;
	}

	self.dateController = [[MBDateController alloc] init];
	[self.view.window beginSheet:self.dateController.window completionHandler:^(NSModalResponse returnCode) {
		if (returnCode == NSModalResponseOK) {
			self.postedAt = self.dateController.date;
			self.isDraft = NO;
			self.isSending = YES;
			[self performManualActionAfterAutosave:^{
				self.view.window.documentEdited = NO;
				[self uploadPost];
			}];
        }
        self.dateController = nil;
	}];
}

- (IBAction) generateSummary:(id)sender
{
	if (self.hasClosed || self.summaryClient || ![RFSettings boolForKey:kIsUsingAI]) {
		return;
	}

	[self.summaryProgress startAnimation:nil];
	
	NSString* s = [self currentText];
	
	NSString* destination_uid = [self currentDestinationUID];
	NSURL* url = [NSURL URLWithString:destination_uid];

	RFClient* client = [[RFClient alloc] initWithFormat:@"/account/posts/%@/summarize", url.host];
	self.summaryClient = client;
	[self updateGenerateEnabled];
	NSDictionary* args = @{
		@"text": s,
		@"id": @""
	};
	[client postWithParams:args completion:^(UUHttpResponse* response) {
		RFDispatchMainAsync (^{
			if (client != self.summaryClient) {
				return;
			}
			if (response.httpError || ![response.parsedResponse isKindOfClass:[NSDictionary class]] || response.parsedResponse[@"error"]) {
				[self stopGeneratingSummary];
				return;
			}
			[self scheduleSummaryCheck:1];
		});
	}];
}

- (void) stopGeneratingSummary
{
	[self.summaryTimer invalidate];
	self.summaryTimer = nil;
	self.summaryClient = nil;
	[self.summaryProgress stopAnimation:nil];
	[self updateGenerateEnabled];
}

- (void) scheduleSummaryCheck:(NSInteger)attempt
{
	RFClient* client = self.summaryClient;
	self.summaryTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:NO block:^(NSTimer* timer) {
		if (![RFSettings boolForKey:kIsUsingAI]) {
			[self stopGeneratingSummary];
			return;
		}
		[client getWithCompletion:^(UUHttpResponse* response) {
			RFDispatchMainAsync(^{
				if (client != self.summaryClient) {
					return;
				}
				NSDictionary* result = [response.parsedResponse isKindOfClass:[NSDictionary class]] ? response.parsedResponse : nil;
				NSDictionary* latest = [result[@"latest"] isKindOfClass:[NSDictionary class]] ? result[@"latest"] : nil;
				NSString* summary = latest[@"summary"];
				if (response.httpError || !latest) {
					[self stopGeneratingSummary];
				}
				else if ([summary isKindOfClass:[NSString class]] && summary.length > 0) {
					self.summaryTextView.string = summary;
					[self summaryTextDidChange:nil];
					[self updateEditedState];
				}
				else if (attempt < kMaxSummaryChecks) {
					[self scheduleSummaryCheck:attempt + 1];
				}
				else {
					[self stopGeneratingSummary];
				}
			});
		}];
	}];
}

- (void) uploadPost
{
	// upload photos and then text
	NSString* s = [self currentText];
	if ((s.length > 0) || (self.attachedPhotos.count > 0)) {
		if (self.attachedPhotos.count > 0) {
			if ([s hasPrefix:@"@"] && [self hasSnippetsBlog] && ![self prefersExternalBlog]) {
				NSString* msg = @"When replying to another Micro.blog user, photos are not currently supported. Start the post with different text and @-mention the user elsewhere in the post to make this a microblog post with inline photos on your site.";
				[NSAlert rf_showOneButtonAlert:@"Replies Can't Use Photos" message:msg button:@"OK" completionHandler:NULL];
				[self hideProgressHeader];
				return;
			}
			
			self.queuedPhotos = [self.attachedPhotos copy];
			[self uploadNextPhoto];
		}
		else {
			[self uploadText:s];
		}
	}
}

- (void) showProgressHeader:(NSString *)statusText
{
	[self startProgressAnimation];
}

- (void) hideProgressHeader
{
	self.isSending = NO;
	if (self.attachedPhotos.count > 0 || self.pendingSavedMediaURLs.count > 0) {
		self.view.window.documentEdited = YES;
	}
	[self stopProgressAnimation];
	if (self.serverAutosavePausedForManualAction) {
		[self resumeServerAutosaveAfterManualAction];
	}
}

- (void) startProgressAnimation
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kPostStartProgressNotification object:self];
}

- (void) stopProgressAnimation
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kPostStopProgressNotification object:self];
}

- (void) sendUpdatedDraftNotification
{
	if (self.editingPost.isDraft && (self.boundDestinationUID.length == 0)) {
		self.boundDestinationUID = [RFSettings stringForKey:kCurrentDestinationUID];
		self.serverAutosaveSiteID = [self currentServerAutosaveSiteID];
		[self setupBlogName];
	}
	if (!self.view.window.documentEdited) {
		self.savedEditorFingerprint = [self currentServerAutosaveFingerprint];
		self.serverAutosaveSavedFingerprint = self.savedEditorFingerprint;
		self.serverAutosaveLastSavedAt = [NSDate date];
	}
	if (self.serverAutosaveHasShownStatus && self.serverAutosaveStatusHandler) {
		self.serverAutosaveStatusHandler([self serverAutosaveStatusForDate:[NSDate date]]);
	}
	[self refreshServerAutosaveIdentityIfNeeded];
	[self resumeServerAutosaveAfterManualAction];
	[[NSNotificationCenter defaultCenter] postNotificationName:kDraftDidUpdateNotification object:self];
}

- (void) refreshServerAutosaveIdentityIfNeeded
{
	if (![self hasSnippetsBlog] || [self prefersExternalBlog] || !self.editingPost.isDraft || (self.editingPost.postID.integerValue > 0) || (self.editingPost.url.length == 0)) {
		return;
	}

	NSString* destination_uid = [self currentDestinationUID];
	NSDictionary* args = @{
		@"q": @"source",
		@"url": self.editingPost.url,
		@"mp-destination": destination_uid
	};
	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		RFDispatchMainAsync(^{
			if (self.serverAutosaveStopped || ![response.parsedResponse isKindOfClass:[NSDictionary class]]) {
				return;
			}
			NSDictionary* properties = [response.parsedResponse objectForKey:@"properties"];
			id uid = [[properties objectForKey:@"uid"] firstObject];
			if ([uid respondsToSelector:@selector(integerValue)] && ([uid integerValue] > 0)) {
				self.editingPost.postID = @([uid integerValue]);
				self.serverAutosaveSiteID = [self currentServerAutosaveSiteID];
				[self serverAutosaveContentDidChange];
			}
		});
	}];
}

- (void) finishSavingDraftWithPhotoURLs:(NSArray *)photoURLs submittedPayload:(NSDictionary *)submittedPayload
{
	self.editingPost.isDraft = YES;
	self.boundDestinationUID = submittedPayload[@"destination_uid"] ?: [self currentDestinationUID];
	self.serverAutosaveSiteID = [self currentServerAutosaveSiteID];
	[self setupBlogName];
	NSArray* video_urls = submittedPayload[@"video_urls"] ?: @[];
	NSArray* media_urls = [photoURLs arrayByAddingObjectsFromArray:video_urls];
	if (media_urls.count == 0) {
		[self hideProgressHeader];
		[self sendUpdatedDraftNotification];
		return;
	}

	self.pendingSavedMediaURLs = media_urls;
	NSMutableDictionary* pending_payload = [submittedPayload mutableCopy];
	pending_payload[@"photo_urls"] = photoURLs;
	self.pendingSavedMediaPayload = pending_payload;
	for (RFPhoto* photo in self.attachedPhotos) {
		if ([media_urls containsObject:photo.publishedURL]) {
			// These uploads now belong to the saved post, even if refreshing fails.
			photo.isUndeletable = YES;
		}
	}
	[self refreshSavedDraftMediaWithCompletion:nil];
}

- (NSString *) attachmentHTMLFromSavedContent:(NSString *)content photoURLs:(NSArray *)photoURLs videoURLs:(NSArray *)videoURLs
{
	if (photoURLs.count == 0 && videoURLs.count == 0) {
		return nil;
	}
	// The server may normalize URLs or @mentions in the submitted text. Match
	// only the appended images, in order, instead of assuming an unchanged prefix.
	NSMutableString* pattern = [NSMutableString string];
	for (NSString* url in photoURLs) {
		NSString* escaped_url = [NSRegularExpression escapedPatternForString:url];
		[pattern appendFormat:@"<img\\s+src=\"%@\"(?:[^\"'>]|\"[^\"]*\"|'[^']*')*>\\s*", escaped_url];
	}
	// New posts can also contain videos after the photos. Keep their existing
	// save flow working, including a composer that was autosaved before upload.
	for (NSString* url in videoURLs) {
		NSString* escaped_url = [NSRegularExpression escapedPatternForString:url];
		[pattern appendFormat:@"<video\\s+(?:[^\"'>]|\"[^\"]*\"|'[^']*')*src=\"%@\"\\s*>\\s*</video>\\s*", escaped_url];
	}
	[pattern appendString:@"\\z"];
	NSRegularExpression* regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:NULL];
	NSTextCheckingResult* match = [regex firstMatchInString:content options:0 range:NSMakeRange(0, content.length)];
	return match ? [content substringWithRange:match.range] : nil;
}

- (void) refreshSavedDraftMediaWithCompletion:(void (^)(void))completionHandler
{
	NSArray* media_urls = self.pendingSavedMediaURLs;
	NSDictionary* submitted_payload = self.pendingSavedMediaPayload;
	NSString* submitted_text = submitted_payload[@"text"];
	NSString* post_url = self.editingPost.url;
	if (post_url.length == 0) {
		self.view.window.documentEdited = YES;
		[self hideProgressHeader];
		[NSAlert rf_showOneButtonAlert:@"Error Refreshing Draft" message:@"The draft was saved, but Micro.blog did not return its URL." button:@"OK" completionHandler:NULL];
		return;
	}
	[self showProgressHeader:@"Refreshing saved photos..."];

	NSString* destination_uid = [self currentDestinationUID];

	NSDictionary* args = @{
		@"q": @"source",
		@"url": post_url,
		@"mp-destination": destination_uid
	};

	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		RFDispatchMainAsync (^{
			if (self.hasClosed) {
				return;
			}
			NSString* error_message = nil;
			NSString* content = nil;

			if (response.httpError) {
				error_message = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
			}
			else if (response.parsedResponse && [response.parsedResponse isKindOfClass:[NSDictionary class]] && response.parsedResponse[@"error"]) {
				id description = response.parsedResponse[@"error_description"];
				if ([description isKindOfClass:[NSString class]]) {
					error_message = description;
				}
			}
			else if ([response.parsedResponse isKindOfClass:[NSDictionary class]]) {
				id properties = [response.parsedResponse objectForKey:@"properties"];
				if ([properties isKindOfClass:[NSDictionary class]]) {
					id content_values = [properties objectForKey:@"content"];
					if ([content_values isKindOfClass:[NSArray class]]) {
						id first_content = [content_values firstObject];
						if ([first_content isKindOfClass:[NSString class]]) {
							content = first_content;
						}
					}
				}
			}

			NSString* appended_html = content ? [self attachmentHTMLFromSavedContent:content photoURLs:submitted_payload[@"photo_urls"] videoURLs:submitted_payload[@"video_urls"]] : nil;
			if (content != nil && appended_html.length == 0) {
				error_message = @"The draft was saved, but Micro.blog did not include the photo HTML in its updated content.";
				content = nil;
			}

			if (content != nil) {
				NSString* current_text = [self currentText];
				NSRange selected_range = self.textView.selectedRange;
				NSString* saved_text = [(submitted_text.length > 0 ? [submitted_text stringByAppendingString:@"\n\n"] : @"") stringByAppendingString:appended_html];
				BOOL already_appended = ![submitted_text hasSuffix:appended_html] && [current_text hasSuffix:appended_html];

				// Keep the original text and any newer edits intact. Appending only
				// the media also preserves the ranges used by the editor's undo history.
				if (!already_appended) {
					NSString* insertion = [(current_text.length > 0 ? @"\n\n" : @"") stringByAppendingString:appended_html];
					[self.textUndoManager disableUndoRegistration];
					[self.textView.textStorage replaceCharactersInRange:NSMakeRange(current_text.length, 0) withString:insertion];
					[self.textUndoManager enableUndoRegistration];
					self.textView.selectedRange = selected_range;
				}

				NSSet* uploaded_urls = [NSSet setWithArray:media_urls];
				NSMutableArray* remaining_photos = [NSMutableArray array];
				for (RFPhoto* photo in self.attachedPhotos) {
					if (![uploaded_urls containsObject:photo.publishedURL]) {
						[remaining_photos addObject:photo];
					}
					else {
						[photo removeTemporaryVideo];
					}
				}

				self.attachedPhotos = remaining_photos;
				[self.photosCollectionView reloadData];
				self.photosHeightConstraint.animator.constant = (remaining_photos.count > 0) ? 100 : 0;

				self.initialText = saved_text;
				self.editingPost.text = content;
				self.pendingSavedMediaURLs = nil;
				self.pendingSavedMediaPayload = nil;
				NSMutableDictionary* saved_payload = [submitted_payload mutableCopy];
				saved_payload[@"text"] = saved_text;
				saved_payload[@"attachment_count"] = @0;
				self.savedEditorFingerprint = [self serverAutosaveFingerprintForPayload:saved_payload siteID:[self currentServerAutosaveSiteID]];
				self.serverAutosaveSavedFingerprint = self.savedEditorFingerprint;
				self.view.window.documentEdited = ![[self currentServerAutosaveFingerprint] isEqualToString:self.savedEditorFingerprint];
				[self updateLibraryAttachmentSpacing];
				[self updateRemainingChars];
				[self updateTitleHeader];
				[self updateGenerateEnabled];

				[self hideProgressHeader];
				if (completionHandler) {
					completionHandler();
				}
				else {
					[self sendUpdatedDraftNotification];
				}
			}
			else {
				if (error_message.length == 0) {
					error_message = @"The draft was saved, but Micro.blog did not return its updated content.";
				}
				self.view.window.documentEdited = YES;
				[self hideProgressHeader];
				[NSAlert rf_showOneButtonAlert:@"Error Refreshing Draft" message:error_message button:@"OK" completionHandler:NULL];
			}
		});
	}];
}

- (void) sendUpdatedReplyNotification
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kReplyDidUpdateNotification object:self];
}

- (void) updateRemainingChars
{
	if (!self.isReply && [self currentTitle].length > 0) {
		self.remainingField.hidden = YES;
	}
	else if ([self isPage]) {
		self.remainingField.hidden = YES;
	}
	else {
		self.remainingField.hidden = NO;
	}

	NSInteger max_chars = [self maxCharsForCurrentText];
	NSInteger num_chars = [self currentProcessedMarkup].length;
	NSInteger num_remaining = max_chars - num_chars;

	NSString* s = [NSString stringWithFormat:@"%ld/%ld", (long)num_chars, (long)max_chars];
	NSMutableAttributedString* attr = [[NSMutableAttributedString alloc] initWithString:s];
	NSUInteger num_len = [[s componentsSeparatedByString:@"/"] firstObject].length;

	NSMutableParagraphStyle* para = [[NSMutableParagraphStyle alloc] init];
	para.alignment = NSTextAlignmentRight;
	[attr addAttribute:NSParagraphStyleAttributeName value:para range:NSMakeRange (0, s.length)];

	if (num_remaining < 0) {
		[attr addAttribute:NSForegroundColorAttributeName value:[NSColor colorWithCalibratedRed:1.0 green:0.3764 blue:0.3411 alpha:1.0] range:NSMakeRange (0, num_len)];
		self.remainingField.attributedStringValue = attr;
	}
	else {
		[attr addAttribute:NSForegroundColorAttributeName value:[NSColor textColor] range:NSMakeRange (0, num_len)];
	}

	self.remainingField.attributedStringValue = attr;
}

- (NSString *) replyErrorMessageForResponse:(UUHttpResponse *)response
{
	NSDictionary* result = [response.parsedResponse isKindOfClass:[NSDictionary class]] ? response.parsedResponse : nil;
	id server_error = result[@"error"];
	BOOL has_server_error = server_error != nil && server_error != [NSNull null];
	NSInteger status_code = response.httpResponse.statusCode;
	BOOL http_success = status_code >= 200 && status_code < 300;
	if (!has_server_error && !response.httpError && http_success) {
		return nil;
	}

	// Replies return a message in "error"; Micropub uses "error_description".
	for (NSString* key in @[ @"error_description", @"error" ]) {
		id value = result[key];
		if ([value isKindOfClass:[NSString class]]) {
			NSString* message = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
			if (message.length > 0) {
				return message;
			}
		}
	}

	if (response.httpError) {
		return [response.httpError mb_networkMessageWithResponse:http_success ? nil : response.httpResponse];
	}
	if (!http_success && status_code > 0) {
		NSError* error = [NSError errorWithDomain:kUUHttpSessionErrorDomain code:UUHttpSessionErrorHttpError userInfo:nil];
		return [error mb_networkMessageWithResponse:response.httpResponse];
	}
	return @"The reply could not be sent. Please try again.";
}

- (void) uploadText:(NSString *)text
{
	if (self.isReply) {
		[self showProgressHeader:@"Now sending your reply..."];
		if (self.editingPost.postID == nil) {
			RFClient* client = [[RFClient alloc] initWithPath:@"/posts/reply"];
			NSDictionary* args = @{
				@"id": self.replyPostID,
				@"text": text
			};
			[client postWithParams:args completion:^(UUHttpResponse* response) {
				RFDispatchMainAsync (^{
					NSString* msg = [self replyErrorMessageForResponse:response];
					if (msg) {
						[self hideProgressHeader];
						[NSAlert rf_showOneButtonAlert:@"Error Sending Reply" message:msg button:@"OK" completionHandler:NULL];
					}
					else {
						[self sendUpdatedReplyNotification];
						[self closeWithoutSaving];
					}
				});
			}];
		}
		else {
			RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
			NSDictionary* info = @{
				@"action": @"update",
				@"url": self.editingPost.url,
				@"replace": @{
					@"content": text
				}
			};
			
			[client postWithObject:info completion:^(UUHttpResponse* response) {
				RFDispatchMainAsync (^{
					NSString* msg = [self replyErrorMessageForResponse:response];
					if (msg) {
						[self hideProgressHeader];
						[NSAlert rf_showOneButtonAlert:@"Error Sending Reply" message:msg button:@"OK" completionHandler:NULL];
					}
					else {
						[self sendUpdatedReplyNotification];
						[self closeWithoutSaving];
					}
				});
			}];
		}
	}
	else {
		NSString* summary = self.summaryTextView.string;
		
		[self showProgressHeader:@"Now publishing to your microblog..."];
		if ([self hasSnippetsBlog] && ![self prefersExternalBlog]) {
			RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
			NSString* destination_uid = [self currentDestinationUID];
			NSMutableDictionary* submitted_payload = [[self currentServerAutosavePayload] mutableCopy];
			submitted_payload[@"destination_uid"] = destination_uid;
			NSArray* category_names = self.selectedCategories;
			NSArray* crosspost_uids = self.selectedCrosspostUIDs;
			
			// if everything unselected, we need to send some value so the server knows not to run all services
			if (crosspost_uids.count == 0) {
				crosspost_uids = @[ @"" ];
			}
			
			NSMutableArray* photo_urls = [NSMutableArray array];
			NSMutableArray* photo_alts = [NSMutableArray array];
			NSMutableArray* photo_values = [NSMutableArray array];
			NSMutableArray* video_urls = [NSMutableArray array];
			NSMutableArray* video_alts = [NSMutableArray array];

			for (RFPhoto* photo in self.attachedPhotos) {
				if (photo.isVideo) {
					[video_urls addObject:photo.publishedURL];
					[video_alts addObject:photo.altText];
				}
				else {
					[photo_urls addObject:photo.publishedURL];
					[photo_alts addObject:photo.altText];
					// Micro.blog's update API inserts alt text directly into the HTML.
					NSString* escaped_alt = [photo.altText stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
					escaped_alt = [escaped_alt stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
					escaped_alt = [escaped_alt stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
					escaped_alt = [escaped_alt stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
					[photo_values addObject:@{ @"value": photo.publishedURL, @"alt": escaped_alt }];
				}
			}
			NSArray* uploaded_photo_urls = [photo_urls copy];
			submitted_payload[@"video_urls"] = [video_urls copy];

			if (self.editingPost) {
				NSMutableDictionary* replace_info = [@{
					@"name": [self currentTitle],
					@"content": text,
					@"summary": summary,
					@"category": category_names,
					@"post-status": [self currentStatus]
				} mutableCopy];
				if (photo_values.count > 0) {
					[replace_info setObject:photo_values forKey:@"photo"];
				}
				if (video_urls.count > 0) {
					[replace_info setObject:video_urls forKey:@"video"];
				}

				NSDictionary* info = @{
					@"action": @"update",
					@"url": self.editingPost.url,
					@"mp-destination": destination_uid,
					@"mp-syndicate-to": crosspost_uids,
					@"replace": replace_info
				};

				if (self.postedAt) {
					NSMutableDictionary* new_info = [info mutableCopy];
					NSMutableDictionary* new_replace = [[info objectForKey:@"replace"] mutableCopy];
					[new_replace setObject:[self.postedAt uuRfc3339StringForUTCTimeZone] forKey:@"published"];
					[new_info setObject:new_replace forKey:@"replace"];
					info = new_info;
				}
				
				[client postWithObject:info completion:^(UUHttpResponse* response) {
					RFDispatchMainAsync (^{
						if (response.parsedResponse && [response.parsedResponse isKindOfClass:[NSDictionary class]] && response.parsedResponse[@"error"]) {
							[self hideProgressHeader];
							NSString* msg = response.parsedResponse[@"error_description"];
							[NSAlert rf_showOneButtonAlert:@"Error Sending Post" message:msg button:@"OK" completionHandler:NULL];
						}
						else if (response.httpError) {
							[self hideProgressHeader];
							NSString* msg = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
							[NSAlert rf_showOneButtonAlert:@"Error Sending Post" message:msg button:@"OK" completionHandler:NULL];
						}
						else if (!self.isDraft) {
							[self closeWithoutSaving];
						}
						else {
							[self finishSavingDraftWithPhotoURLs:uploaded_photo_urls submittedPayload:submitted_payload];
						}
					});
				}];
			}
			else {
				NSDictionary* args = @{
					@"name": [self currentTitle],
					@"content": text,
					@"summary": summary,
					@"photo[]": photo_urls,
					@"mp-photo-alt[]": photo_alts,
					@"video[]": video_urls,
					@"mp-video-alt[]": video_alts,
					@"mp-destination": destination_uid,
					@"mp-channel": self.channel,
					@"category[]": category_names,
					@"mp-syndicate-to[]": crosspost_uids,
					@"post-status": [self currentStatus]
				};

				if (self.postedAt) {
					NSMutableDictionary* new_args = [args mutableCopy];
					[new_args setObject:[self.postedAt uuRfc3339StringForUTCTimeZone] forKey:@"published"];
					args = new_args;
				}

				[client postWithParams:args completion:^(UUHttpResponse* response) {
					RFDispatchMainAsync (^{
						if (response.parsedResponse && [response.parsedResponse isKindOfClass:[NSDictionary class]] && response.parsedResponse[@"error"]) {
							[self hideProgressHeader];
							NSString* msg = response.parsedResponse[@"error_description"];
							[NSAlert rf_showOneButtonAlert:@"Error Sending Post" message:msg button:@"OK" completionHandler:NULL];
						}
						else if (response.httpError) {
							[self hideProgressHeader];
							NSString* msg = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
							[NSAlert rf_showOneButtonAlert:@"Error Sending Post" message:msg button:@"OK" completionHandler:NULL];
						}
						else if (!self.isDraft) {
							[self closeWithoutSaving];
						}
						else {
							self.editingPost = [[RFPost alloc] init];
							self.editingPost.url = response.parsedResponse[@"url"];
							self.editingPost.isDraft = YES;
							[self finishSavingDraftWithPhotoURLs:uploaded_photo_urls submittedPayload:submitted_payload];
						}
					});
				}];
			}
		}
		else if ([self hasMicropubBlog]) {
			NSString* micropub_endpoint = [RFSettings stringForKey:kExternalMicropubPostingEndpoint];
			RFMicropub* client = [[RFMicropub alloc] initWithURL:micropub_endpoint];
			NSDictionary* args;
			if ([self.attachedPhotos count] > 0) {
				NSMutableArray* photo_urls = [NSMutableArray array];
				NSMutableArray* photo_alts = [NSMutableArray array];
				NSMutableArray* video_urls = [NSMutableArray array];
				NSMutableArray* video_alts = [NSMutableArray array];

				for (RFPhoto* photo in self.attachedPhotos) {
					if (photo.isVideo) {
						[video_urls addObject:photo.publishedURL];
						[video_alts addObject:photo.altText];
					}
					else {
						[photo_urls addObject:photo.publishedURL];
						[photo_alts addObject:photo.altText];
					}
				}

				args = @{
					@"h": @"entry",
					@"name": [self currentTitle],
					@"content": text,
					@"summary": summary,
					@"photo[]": photo_urls,
					@"mp-photo-alt[]": photo_alts,
					@"video[]": video_urls,
					@"mp-video-alt[]": video_alts,
					@"post-status": [self currentStatus]
				};
			}
			else {
				args = @{
					@"h": @"entry",
					@"name": [self currentTitle],
					@"content": text,
					@"post-status": [self currentStatus]
				};
			}
			
			[client postWithParams:args completion:^(UUHttpResponse* response) {
				RFDispatchMainAsync (^{
					if (response.parsedResponse && [response.parsedResponse isKindOfClass:[NSDictionary class]] && response.parsedResponse[@"error"]) {
						[self hideProgressHeader];
						NSString* msg = response.parsedResponse[@"error_description"];
						[NSAlert rf_showOneButtonAlert:@"Error Sending Post" message:msg button:@"OK" completionHandler:NULL];
					}
					else if (response.httpError) {
						[self hideProgressHeader];
						NSString* msg = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
						[NSAlert rf_showOneButtonAlert:@"Error Sending Post" message:msg button:@"OK" completionHandler:NULL];
					}
					else if (!self.isDraft) {
						[self closeWithoutSaving];
					}
					else {
						[self hideProgressHeader];
					}
				});
			}];
		}
		else {
			NSString* xmlrpc_endpoint = [RFSettings stringForKey:kExternalBlogEndpoint];
			NSString* blog_s = [RFSettings stringForKey:kExternalBlogID];
			NSString* username = [RFSettings stringForKey:kExternalBlogUsername];
			NSString* password = [SAMKeychain passwordForService:@"ExternalBlog" account:username];
			
			NSString* post_text = text;
			NSString* app_key = @"";
			NSNumber* blog_id = [NSNumber numberWithInteger:[blog_s integerValue]];
			RFBoolean* publish = [[RFBoolean alloc] initWithBool:YES];

			NSString* post_format = [RFSettings stringForKey:kExternalBlogFormat];
			NSString* post_category = [RFSettings stringForKey:kExternalBlogCategory];

			NSArray* params;
			NSString* method_name;

			if ([[RFSettings stringForKey:kExternalBlogApp] isEqualToString:@"WordPress"]) {
				NSMutableDictionary* content = [NSMutableDictionary dictionary];
				
				content[@"post_status"] = @"publish";
				content[@"post_title"] = [self currentTitle];
				content[@"post_content"] = post_text;
				if (post_format.length > 0) {
					if ([self currentTitle].length > 0) {
						content[@"post_format"] = @"Standard";
					}
					else {
						content[@"post_format"] = post_format;
					}
				}
				if (post_category.length > 0) {
					content[@"terms"] = @{
						@"category": @[ post_category ]
					};
				}

				params = @[ blog_id, username, password, content ];
				method_name = @"wp.newPost";
			}
			else {
				params = @[ app_key, blog_id, username, password, post_text, publish ];
				method_name = @"blogger.newPost";
			}
			
			RFXMLRPCRequest* request = [[RFXMLRPCRequest alloc] initWithURL:xmlrpc_endpoint];
			[request sendMethod:method_name params:params completion:^(UUHttpResponse* response) {
				RFXMLRPCParser* xmlrpc = [RFXMLRPCParser parsedResponseFromData:response.rawResponse];
				RFDispatchMainAsync ((^{
					if (xmlrpc.responseFault) {
						NSString* s = [NSString stringWithFormat:@"%@ (error: %@)", xmlrpc.responseFault[@"faultString"], xmlrpc.responseFault[@"faultCode"]];
						[NSAlert rf_showOneButtonAlert:@"Error Sending Post" message:s button:@"OK" completionHandler:NULL];
						[self hideProgressHeader];
						self.photoButton.hidden = NO;
					}
					else if (response.httpError) {
						[self hideProgressHeader];
						NSString* msg = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
						[NSAlert rf_showOneButtonAlert:@"Error Sending Post" message:msg button:@"OK" completionHandler:NULL];
					}
					else if (!self.isDraft) {
						[self closeWithoutSaving];
					}
					else {
						[self hideProgressHeader];
					}
				}));
			}];
		}
	}
}

- (void) uploadNextPhoto
{
	RFPhoto* photo = [self.queuedPhotos firstObject];
	if (photo) {
		NSMutableArray* new_photos = [self.queuedPhotos mutableCopy];
		[new_photos removeObjectAtIndex:0];
		self.queuedPhotos = new_photos;
		
		// we only need to upload if no URL already
		if (photo.publishedURL.length == 0) {
			[self uploadPhoto:photo completion:^{
				[self uploadNextPhoto];
			}];
		}
		else {
			[self uploadNextPhoto];
		}
	}
	else {
		NSString* s = [self currentText];
		
		if ([self prefersExternalBlog] && ![self hasMicropubBlog]) {
			if (s.length > 0) {
				s = [s stringByAppendingString:@"\n\n"];
			}

			for (RFPhoto* photo in self.attachedPhotos) {
				CGSize original_size = photo.thumbnailImage.size;
				CGFloat width = 0;
				CGFloat height = 0;

				if (original_size.width > original_size.height) {
					if (original_size.width > 600.0) {
						width = 600.0;
					}
					else {
						width = original_size.width;
					}
					height = width / original_size.width * original_size.height;
				}
				else {
					if (original_size.height > 600.0) {
						height = 600.0;
					}
					else {
						height = original_size.height;
					}
					width = height / original_size.height * original_size.width;
				}

				if (photo.isVideo) {
					s = [s stringByAppendingFormat:@"<video controls=\"controls\" src=\"%@\" width=\"%.0f\" height=\"%.0f\" alt=\"%@\"></video>", photo.publishedURL, width, height, photo.altText];
				}
				else {
					s = [s stringByAppendingFormat:@"<img src=\"%@\" width=\"%.0f\" height=\"%.0f\" alt=\"%@\">", photo.publishedURL, width, height, photo.altText];
				}
			}
		}

		[self uploadText:s];
	}
}

- (void) uploadPhoto:(RFPhoto *)photo completion:(void (^)(void))handler
{
	if (self.attachedPhotos.count > 0) {
		[self showProgressHeader:@"Uploading photos..."];
	}
	else if (photo.isVideo) {
		[self showProgressHeader:@"Uploading video..."];
	}
	else {
		[self showProgressHeader:@"Uploading photo..."];
	}
	
	if (photo.isVideo) {
		[self uploadVideoPhoto:photo completion:handler];
		return;
	}

	NSData* d;

	if (photo.isGIF) {
		d = [NSData dataWithContentsOfURL:photo.fileURL];
	}
	else if (photo.isPNG) {
		d = [NSData dataWithContentsOfURL:photo.fileURL];
	}
	else {
		d = [photo jpegData];
	}
	
	if (d) {
		NSString* filename = photo.fileURL.lastPathComponent;
		if ([self hasSnippetsBlog] && ![self prefersExternalBlog]) {
			RFClient* client = [[RFClient alloc] initWithPath:@"/micropub/media"];
			NSString* destination_uid = [self currentDestinationUID];
			NSDictionary* args = @{
				@"mp-destination": destination_uid
			};
			[client uploadImageData:d named:@"file" filename:filename httpMethod:@"POST" queryArguments:args isVideo:photo.isVideo isGIF:photo.isGIF isPNG:photo.isPNG completion:^(UUHttpResponse* response) {
				RFDispatchMainAsync (^{
					if (response.httpError) {
						NSString* msg = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
						[NSAlert rf_showOneButtonAlert:@"Error Uploading Photo" message:msg button:@"OK" completionHandler:NULL];
						[self hideProgressHeader];
					}
					else {
						NSDictionary* headers = response.httpResponse.allHeaderFields;
						NSString* image_url = headers[@"Location"];
						if (image_url.length == 0) {
							[NSAlert rf_showOneButtonAlert:@"Error Uploading Photo" message:@"Photo URL was blank." button:@"OK" completionHandler:NULL];
							[self hideProgressHeader];
						}
						else {
							photo.publishedURL = image_url;
							handler();
						}
					}
				});
			}];
		}
		else if ([self hasMicropubBlog]) {
			NSString* micropub_endpoint = [RFSettings stringForKey:kExternalMicropubMediaEndpoint];
			RFMicropub* client = [[RFMicropub alloc] initWithURL:micropub_endpoint];
			NSDictionary* args = @{
			};
			[client uploadImageData:d named:@"file" filename:filename httpMethod:@"POST" queryArguments:args isVideo:photo.isVideo isGIF:photo.isGIF isPNG:photo.isPNG completion:^(UUHttpResponse* response) {
				RFDispatchMainAsync (^{
					if (response.httpError) {
						NSString* msg = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
						[NSAlert rf_showOneButtonAlert:@"Error Uploading Photo" message:msg button:@"OK" completionHandler:NULL];
						[self hideProgressHeader];
					}
					else {
						NSDictionary* headers = response.httpResponse.allHeaderFields;
						NSString* image_url = headers[@"Location"];
						if (image_url.length == 0) {
							[NSAlert rf_showOneButtonAlert:@"Error Uploading Photo" message:@"Photo URL was blank." button:@"OK" completionHandler:NULL];
							[self hideProgressHeader];
						}
						else {
							photo.publishedURL = image_url;
							handler();
						}
					}
				});
			}];
		}
		else {
			NSString* xmlrpc_endpoint = [RFSettings stringForKey:kExternalBlogEndpoint];
			NSString* blog_s = [RFSettings stringForKey:kExternalBlogID];
			NSString* username = [RFSettings stringForKey:kExternalBlogUsername];
			NSString* password = [SAMKeychain passwordForService:@"ExternalBlog" account:username];
			
			NSNumber* blog_id = [NSNumber numberWithInteger:[blog_s integerValue]];
			NSString* filename = [[[[NSString uuGenerateUUIDString] lowercaseString] stringByReplacingOccurrencesOfString:@"-" withString:@""] stringByAppendingPathExtension:@"jpg"];
			
			if (!blog_id || !username || !password) {
				[NSAlert rf_showOneButtonAlert:@"Error Uploading Photo" message:@"Your blog settings were not saved correctly. Try signing out and trying again." button:@"OK" completionHandler:NULL];
				[self hideProgressHeader];
				self.photoButton.hidden = NO;
				return;
			}
			
			NSArray* params = @[ blog_id, username, password, @{
				@"name": filename,
				@"type": @"image/jpeg",
				@"bits": d
			}];
			NSString* method_name = @"metaWeblog.newMediaObject";

			RFXMLRPCRequest* request = [[RFXMLRPCRequest alloc] initWithURL:xmlrpc_endpoint];
			[request sendMethod:method_name params:params completion:^(UUHttpResponse* response) {
				RFXMLRPCParser* xmlrpc = [RFXMLRPCParser parsedResponseFromData:response.rawResponse];
				RFDispatchMainAsync ((^{
					if (xmlrpc.responseFault) {
						NSString* s = [NSString stringWithFormat:@"%@ (error: %@)", xmlrpc.responseFault[@"faultString"], xmlrpc.responseFault[@"faultCode"]];
						[NSAlert rf_showOneButtonAlert:@"Error Uploading Photo" message:s button:@"OK" completionHandler:NULL];
						[self hideProgressHeader];
						self.photoButton.hidden = NO;
					}
					else {
						NSString* image_url = [[xmlrpc.responseParams firstObject] objectForKey:@"url"];
						if (image_url == nil) {
							image_url = [[xmlrpc.responseParams firstObject] objectForKey:@"link"];
						}
						
						if (image_url == nil) {
							[NSAlert rf_showOneButtonAlert:@"Error Uploading Photo" message:@"Photo URL was blank." button:@"OK" completionHandler:NULL];
							[self hideProgressHeader];
							self.photoButton.hidden = NO;
						}
						else {
							photo.publishedURL = image_url;
							handler();
						}
					}
				}));
			}];
		}
	}
	else {
		[NSAlert rf_showOneButtonAlert:@"Error Uploading Photo" message:@"Could not load photo data." button:@"OK" completionHandler:NULL];
		[self hideProgressHeader];
	}
}

- (void) uploadVideoPhoto:(RFPhoto *)photo completion:(void (^)(void))handler
{
	NSString* video_path = photo.videoAsset.URL.path;
	if (video_path.length == 0) {
		video_path = photo.tempVideoPath;
	}
	if (video_path.length == 0) {
		[self handleVideoUploadFailureWithMessage:@"The video file could not be opened."];
		return;
	}

	MBUploadProgress* uploader = [[MBUploadProgress alloc] init];
	self.videoUploader = uploader;

	__weak typeof(self) weakSelf = self;
	__block BOOL didCompleteUpload = NO;
	__block BOOL reportedFailure = NO;

	[uploader uploadFileInBackground:video_path completion:^(CGFloat percent, NSError* error) {
		__strong typeof(self) strongSelf = weakSelf;
		if (!strongSelf) {
			return;
		}

		NSLog(@"Uploading video: %f", percent);

		if (error && !reportedFailure) {
			reportedFailure = YES;
			NSString* message = [error mb_networkMessageWithResponse:nil];
			[strongSelf handleVideoUploadFailureWithMessage:message];
			return;
		}

		if (!didCompleteUpload && percent >= 1.0) {
			didCompleteUpload = YES;

			// uploadFinished clears the file ID before calling back.
			NSString* file_id = uploader.currentFileID;
			[uploader uploadFinished:^(BOOL success) {
				__strong typeof(self) innerSelf = weakSelf;
				if (!innerSelf) {
					return;
				}

				innerSelf.videoUploader = nil;

				if (!success || file_id.length == 0) {
					[innerSelf handleVideoUploadFailureWithMessage:@"The video upload failed. Please try again."];
					return;
				}

				[innerSelf pollForProcessedVideo:file_id attempt:0 completion:^(NSString* movieURL) {
					photo.publishedURL = movieURL;
					[photo removeTemporaryVideo];

					if (handler) {
						handler();
					}
				}];
			}];
		}
	}];
}

- (void) handleVideoUploadFailureWithMessage:(NSString *)message
{
	[NSAlert rf_showOneButtonAlert:@"Error Uploading Video" message:message button:@"OK" completionHandler:NULL];
	[self hideProgressHeader];
	self.videoUploader = nil;
}

- (void) pollForProcessedVideo:(NSString *)fileID attempt:(NSInteger)attempt completion:(void (^)(NSString *movieURL))handler
{
	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub/media"];
	NSDictionary* args = @{ @"q": @"status", @"file_id": fileID };
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		NSDictionary* json = [response.parsedResponse isKindOfClass:[NSDictionary class]] ? response.parsedResponse : nil;
		NSInteger status_code = response.httpResponse.statusCode;
		BOOL http_success = !response.httpError && status_code >= 200 && status_code < 300;
		NSNumber* processing = [json[@"is_processing"] isKindOfClass:[NSNumber class]] ? json[@"is_processing"] : nil;
		NSString* message = [json[@"error_description"] isKindOfClass:[NSString class]] ? json[@"error_description"] : nil;
		BOOL has_error = message.length > 0 || (json[@"error"] != nil && json[@"error"] != [NSNull null]);

		BOOL retryable = status_code == 0 || status_code >= 500 || (http_success && processing.boolValue);
		if (retryable && !has_error) {
			if (attempt + 1 < kVideoProcessingMaxAttempts) {
				RFDispatchSeconds(kVideoProcessingPollInterval, ^{
					[self pollForProcessedVideo:fileID attempt:(attempt + 1) completion:handler];
				});
				return;
			}
			message = @"The video upload timed out. Please check your uploads before trying again.";
		}

		NSString* movie_url = [json[@"url"] isKindOfClass:[NSString class]] ? json[@"url"] : nil;
		NSURL* url = movie_url.length > 0 ? [NSURL URLWithString:movie_url] : nil;
		RFDispatchMainAsync (^{
			if (http_success && !has_error && processing && !processing.boolValue && url.host.length > 0) {
				handler(movie_url);
			}
			else {
				[self handleVideoUploadFailureWithMessage:message.length > 0 ? message : @"The video could not be processed. Please try again."];
			}
		});
	}];
}

- (void) editAttachedPhotoAccessibilityText:(NSMenuItem *)sender
{
	NSUInteger index = [self.attachedPhotos indexOfObjectIdenticalTo:sender.representedObject];
	if (index != NSNotFound) {
		[self clickedPhotoAtIndex:[NSIndexPath indexPathForItem:index inSection:0]];
	}
}

- (void) removeAttachedPhoto:(NSMenuItem *)sender
{
	if (self.isSending) {
		return;
	}
	RFPhoto* photo = sender.representedObject;
	if ([self.pendingSavedMediaURLs containsObject:photo.publishedURL]) {
		return;
	}
	if ([self.attachedPhotos indexOfObjectIdenticalTo:photo] == NSNotFound) {
		return;
	}
	[photo removeUploadWithCompletion:^{
		// Other attachments may have changed while deleting the upload.
		NSUInteger index = [self.attachedPhotos indexOfObjectIdenticalTo:photo];
		if (index != NSNotFound) {
			[self removePhotoAtIndex:[NSIndexPath indexPathForItem:index inSection:0]];
		}
	}];
}

- (void) clickedPhotoAtIndex:(NSIndexPath *)indexPath
{
	if (self.isSending || indexPath == nil || indexPath.item >= self.attachedPhotos.count || self.altController != nil) {
		return;
	}
	RFPhoto* photo = [self.attachedPhotos objectAtIndex:indexPath.item];
	if ([self.pendingSavedMediaURLs containsObject:photo.publishedURL]) {
		return;
	}
	self.altController = [[RFPhotoAltController alloc] initWithPhoto:photo atIndex:indexPath];
	[self.view.window beginSheet:self.altController.window completionHandler:^(NSModalResponse returnCode) {
        self.altController = nil;
	}];
}

- (void) removePhotoAtIndex:(NSIndexPath *)indexPath
{
	if (indexPath == nil || indexPath.item >= self.attachedPhotos.count) {
		return;
	}
	RFPhoto* photo = [self.attachedPhotos objectAtIndex:indexPath.item];
	[photo removeTemporaryVideo];

	NSMutableArray* new_photos = [self.attachedPhotos mutableCopy];
	[new_photos removeObjectAtIndex:indexPath.item];
	self.attachedPhotos = new_photos;
	[self.photosCollectionView deleteItemsAtIndexPaths:[NSSet setWithObject:indexPath]];
	[self updateEditedState];

	if (self.attachedPhotos.count == 0) {
//		self.photosHeightConstraint.animator.constant = 0;
	}
}

- (void) checkMediaEndpoint
{
	if ([self hasMicropubBlog]) {
		NSString* media_endpoint = [RFSettings stringForKey:kExternalMicropubMediaEndpoint];
		if (media_endpoint.length == 0) {
			NSString* micropub_endpoint = [RFSettings stringForKey:kExternalMicropubPostingEndpoint];
			RFMicropub* client = [[RFMicropub alloc] initWithURL:micropub_endpoint];
			NSDictionary* args = @{
				@"q": @"config"
			};
			[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
				BOOL found = NO;
				if (response.parsedResponse && [response.parsedResponse isKindOfClass:[NSDictionary class]]) {
					NSString* new_endpoint = [response.parsedResponse objectForKey:@"media-endpoint"];
					if (new_endpoint) {
						[RFSettings setString:new_endpoint forKey:kExternalMicropubMediaEndpoint];
						found = YES;
					}
				}
				
				if (!found) {
					RFDispatchMain (^{
						[NSAlert rf_showOneButtonAlert:@"Error Checking Server" message:@"Micropub media-endpoint was not found." button:@"OK" completionHandler:NULL];
					});
				}
			}];
		}
	}
}

- (void) downloadCategories
{
	if ([self hasSnippetsBlog] && ![self prefersExternalBlog]) {
		RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
		NSString* destination_uid = [self currentDestinationUID];

		NSDictionary* args = @{
			@"q": @"category",
			@"mp-destination": destination_uid
		};
		
		[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
			if (response.parsedResponse && [response.parsedResponse isKindOfClass:[NSDictionary class]]) {
				NSArray* categories = [response.parsedResponse objectForKey:@"categories"];
				if (categories) {
					RFDispatchMain (^{
						self.categories = categories;
						if (self.editingPost && ([self.editingPost.categories count] > 0)) {
							self.isShowingCategories = YES;
						}
						[self.categoriesCollectionView reloadData];
						if (self.isShowingCategories) {
							[self updateCategoriesPane];
						}
					});
				}
			}
		}];
	}
}

- (void) downloadBlogs
{
	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
	NSString* destination_uid = [self currentDestinationUID];

	NSDictionary* args = @{
		@"q": @"config",
		@"mp-destination": destination_uid
	};

	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		if (response.parsedResponse && [response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			NSArray* destinations = [response.parsedResponse objectForKey:@"destination"];
			NSArray* syndicate_to = [response.parsedResponse objectForKey:@"syndicate-to"];
			RFDispatchMain (^{
				self.destinations = destinations;
				[RFBlogsController saveCachedDestinationsFrom:self.destinations];

				if (syndicate_to) {
					self.crosspostServices = syndicate_to;

					// select all cross-post options by default (if not editing)
					if (self.editingPost == nil) {
						NSMutableArray* selected_uids = [NSMutableArray array];
						for (NSDictionary* info in self.crosspostServices) {
							[selected_uids addObject:info[@"uid"]];
						}
						self.selectedCrosspostUIDs = selected_uids;
					}

					[self.crosspostCollectionView reloadData];
					if (self.isShowingCrosspostServices) {
						[self updateCrosspostPane];
					}

					if (self.editingPost == nil) {
						[self serverAutosaveContentDidChange];
					}
				}
			});
		}
	}];
}

@end
