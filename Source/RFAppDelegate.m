//
//  AppDelegate.m
//  Snippets for Mac
//
//  Created by Manton Reece on 9/20/15.
//  Copyright © 2015 Riverfold Software. All rights reserved.
//

#import "RFAppDelegate.h"

#import <Sparkle/Sparkle.h>

#import "RFTimelineController.h"
#import "RFWelcomeController.h"
#import "RFPreferencesController.h"
#import "RFInstagramController.h"
#import "MBGlassController.h"
#import "RFExportController.h"
#import "RFWordPressExportController.h"
#import "RFBarExportController.h"
#import "RFMarkdownExportController.h"
#import "RFDayOneExportController.h"
#import "RFPhotoZoomController.h"
#import "MBVideoZoomController.h"
#import "MBAudioPreviewController.h"
#import "RFBookmarkController.h"
#import "RFPostWindowController.h"
#import "RFPostController.h"
#import "RFBlogsController.h"
#import "MBBlogImportController.h"
#import "MBPreviewController.h"
#import "MBEditTagsController.h"
#import "MBAllTagsController.h"
#import "MBLogsController.h"
#import "MBInfoController.h"
#import "MBCollectionsController.h"
#import "MBAboutController.h"
#import "MBBackupsController.h"
#import "MBDistributedWorkController.h"
#import "MBStatsController.h"
#import "RFClient.h"
#import "RFMicropub.h"
#import "RFMacros.h"
#import "SAMKeychain.h"
#import "RFConstants.h"
#import "NSString+Extras.h"
#import "RFSettings.h"
#import "RFAccount.h"
#import "RFPhoto.h"
#import "RFPost.h"
#import "RFUpload.h"
#import "UUString.h"
#import "NSAlert+Extras.h"
#import "NSAppearance+Extras.h"
#import "NSLocale+Format.h"
#import "RFAutoCompleteCache.h"
#import "RFUserCache.h"
#import "MBMenus.h"
#import "MBRobotsModel.h"
#import "NSMenuItem+RSCore.h"

@interface RFAppDelegate () <SUUpdaterDelegate>

@property (strong, nonatomic) NSMutableArray* pendingMarkdown;
@property (assign, nonatomic) BOOL hasPerformedDeferredLaunchSetup;
@property (assign, nonatomic) BOOL hasPerformedDeferredAccountSetup;
@property (assign, nonatomic) BOOL hasCompletedInitialActivation;

- (RFPostWindowController *) postWindowControllerForPost:(RFPost *)post;
- (void) performDeferredLaunchSetup;
- (void) performDeferredAccountSetup;
- (void) verifyAppToken:(NSString *)token showTimelineOnSuccess:(BOOL)showTimelineOnSuccess;

@end

@implementation RFAppDelegate

- (void) applicationDidFinishLaunching:(NSNotification *)notification
{
	if (![[NSUserDefaults standardUserDefaults] boolForKey:@"ShowMenuIcons"]) {
		[NSMenuItem rs_disableIcons];
	}

	[self setupDefaults];
	[self setupNotifications];
	[self setupAppearance];

	self.postWindows = [NSMutableArray array];
	self.photoWindows = [NSMutableArray array];
	// Account settings sync even if the Preferences window is never opened.
	self.prefsController = [[RFPreferencesController alloc] init];

	[self showTimelineOrWelcome];
	for (NSString* markdown in self.pendingMarkdown) {
		[self showPostWithMarkdown:markdown];
	}
	self.pendingMarkdown = nil;
}

- (BOOL) updaterShouldPromptForPermissionToCheckForUpdates:(SUUpdater *)updater
{
	// Sparkle calls this only if there's no saved choice. Keep its second-launch timing.
	if ([[NSUserDefaults standardUserDefaults] boolForKey:@"SUHasLaunchedBefore"]) {
		NSString* message = @"Should Micro.blog automatically check for updates? You can always check for updates manually from the Micro.blog menu.";
		[NSAlert rf_showTwoButtonAlert:@"Check for updates automatically?" message:message okButton:@"Check Automatically" cancelButton:@"Don’t Check" completionHandler:^(NSModalResponse response) {
			if (response == NSAlertFirstButtonReturn || response == NSAlertSecondButtonReturn) {
				updater.automaticallyChecksForUpdates = (response == NSAlertFirstButtonReturn);
			}
		}];
	}
	return NO;
}

- (void) applicationDidBecomeActive:(NSNotification *)notification
{
	[self showMainWindow:nil];
	// Launch already verifies the account, including any cross-posting reset.
	if (!self.hasCompletedInitialActivation) {
		self.hasCompletedInitialActivation = YES;
		return;
	}

	[self.prefsController refreshAccountSettingsIfNeeded];
	if (self.hasPerformedDeferredAccountSetup) {
		[self setupBookmarks];
		[self.statsController sendStats];
	}
}

- (void) applicationDidResignActive:(NSNotification *)notification
{
	if (self.postWindows.count == 0) {
		[MBRobotsModel unloadModel];
	}
}

- (BOOL) applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag
{
	if (self.postWindows.count == 0) {
		[self showMainWindow:nil];
	}
	return YES;
}

- (void) application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls
{
	NSMutableArray* other_urls = [NSMutableArray array];
	for (NSURL* url in urls) {
		if (url.isFileURL) {
			[self openDocumentAtPath:url.path];
		}
		else {
			[other_urls addObject:url];
		}
	}

	if (other_urls.count > 0) {
		[self handleURLs:other_urls];
	}
}

- (void) handleURLs:(NSArray *)urls
{
	NSURL* url = [urls firstObject];
	NSString* param = [url.path stringByReplacingOccurrencesOfString:@"/" withString:@""];
	if ([url.host isEqualToString:@"open"]) {
		[self showConversationWithPostID:param];
	}
	else if ([url.host isEqualToString:@"photo"]) {
		NSString* photo_url = [url.path substringFromIndex:1];
		[self showPhotoWithURL:photo_url altText:@"" allowCopy:NO];
	}
	else if ([url.host isEqualToString:@"user"]) {
		[self showProfileWithUsername:[NSString mb_trimmedPathForURL:url]];
	}
	else if ([url.host isEqualToString:@"conversation"]) {
//		[self showConversationWithPostID:param];
	}
	else if ([url.host isEqualToString:@"signin"]) {
		[self verifyAppToken:param];
	}
	else if ([url.host isEqualToString:@"micropub"]) {
		[self showMicropubWithURL:[url absoluteString]];
	}
	else if ([url.host isEqualToString:@"post"]) {
		NSString* text = [[[url absoluteString] uuFindQueryStringArg:@"text"] uuUrlDecoded];
		NSString* title = [[[url absoluteString] uuFindQueryStringArg:@"title"] uuUrlDecoded];
		[self showPostWithText:text title:title];
	}
	else if ([url.host isEqualToString:@"reply"]) {
		NSString* username = [self.timelineController usernameOfPostID:param];
		[self showReplyWithPostID:param username:username];
	}
	else if ([url.host isEqualToString:@"bookmark"]) {
		NSString* bookmark_url = [[[url absoluteString] uuFindQueryStringArg:@"url"] uuUrlDecoded];
		[self showNewBookmarkWithURL:bookmark_url];
	}
	else if ([url.host isEqualToString:@"tag"]) {
		[self editTagsWithBookmarkID:param];
	}
}

- (BOOL) application:(NSApplication *)sender openFile:(NSString *)path
{
	return [self openDocumentAtPath:path];
}

- (void) application:(NSApplication *)sender openFiles:(NSArray<NSString *> *)filenames
{
	BOOL handled = NO;
	for (NSString* path in filenames) {
		if ([self openDocumentAtPath:path]) {
			handled = YES;
			break;
		}
	}

	[sender replyToOpenOrPrint:handled ? NSApplicationDelegateReplySuccess : NSApplicationDelegateReplyFailure];
}

- (BOOL) openDocumentAtPath:(NSString *)path
{
	NSString* extension = path.pathExtension.lowercaseString;
	if ([extension isEqualToString:@"md"] || [extension isEqualToString:@"markdown"]) {
		NSError* error = nil;
		NSString* markdown = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&error];
		if (!markdown) {
			[NSApp presentError:error];
			return NO;
		}
		[self showPostWithMarkdown:markdown];
		return YES;
	}

	if (![extension isEqualToString:@"bar"] && ![extension isEqualToString:@"zip"]) {
		return NO;
	}

	if (self.blogImportController) {
		[self.blogImportController close];
		self.blogImportController = nil;
	}

	self.blogImportController = [[MBBlogImportController alloc] initWithFile:path];
	[self.blogImportController showWindow:nil];

	return YES;
}

- (void) applicationWillTerminate:(NSNotification *)notification
{
	[RFSettings cleanupTemporaryFolders];
	[RFUserCache cleanupExpiredProfileImages];
}

- (void) removeSandboxedContainer
{
	NSFileManager* fm = [NSFileManager defaultManager];
	NSError* error = nil;
	NSURL* library_url = [fm URLForDirectory:NSLibraryDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:&error];
	if (error == nil) {
		NSURL* container_url = [library_url URLByAppendingPathComponent:@"Containers" isDirectory:YES];
		NSURL* microblog_url = [container_url URLByAppendingPathComponent:@"blog.micro.mac" isDirectory:YES];
		if (microblog_url && [fm fileExistsAtPath:microblog_url.path]) {
			// sanity check that we've found the right folder
			NSURL* data_url = [microblog_url URLByAppendingPathComponent:@"Data" isDirectory:YES];
			if (data_url && [fm fileExistsAtPath:data_url.path]) {
				[fm trashItemAtURL:microblog_url resultingItemURL:nil error:NULL];
			}
		}
	}
}

- (void) showTimelineOrWelcome
{
	BOOL show_timeline = NO;
	
	NSString* username = [RFSettings stringForKey:kAccountUsername];
	if (username) {
		NSString* token = [SAMKeychain passwordForService:@"Micro.blog" account:username];
		if (token) {
			show_timeline = YES;
			self.timelineController = [[RFTimelineController alloc] init];
			[self.timelineController showWindow:nil];

			[self.prefsController recordAIRefreshForUsername:username];
			RFDispatchMainAsync(^{
				[self verifyAppToken:token showTimelineOnSuccess:NO];
			});
		}
	}
	
	if (!show_timeline) {
		self.welcomeController = [[RFWelcomeController alloc] init];
		[self.welcomeController showWindow:nil];

		RFDispatchMainAsync(^{
			[self performDeferredLaunchSetup];
		});
	}
}

- (void) setupDefaults
{
	[[NSUserDefaults standardUserDefaults] registerDefaults:@{
		kTextSizePrefKey: @(kTextSizeMedium),
		kSaveNotesToFolderPrefKey: @YES,
		kSaveKeyToCloudPrefKey: @YES,
		kSaveBackupsToFolderPrefKey: @YES,
		kBackupsToKeepPrefKey: @(kDefaultBackupsToKeep)
	}];
	
	[RFSettings migrateSettings];
}

- (void) setupBackups
{
	self.backupsController = [[MBBackupsController alloc] init];
	[self.backupsController start];
}

- (void) setupDistributedWork
{
	self.distributedWorkController = [[MBDistributedWorkController alloc] init];
	[self.distributedWorkController start];
}

- (void) setupStats
{
	self.statsController = [[MBStatsController alloc] init];
	[self.statsController sendStats];
}

- (void) performDeferredLaunchSetup
{
	if (self.hasPerformedDeferredLaunchSetup) {
		return;
	}
	self.hasPerformedDeferredLaunchSetup = YES;

	RFDispatchThread(^{
		[self removeSandboxedContainer];
	});

	[self setupBackups];
	[self setupDistributedWork];
}

- (void) performDeferredAccountSetup
{
	if (self.hasPerformedDeferredAccountSetup) {
		return;
	}
	self.hasPerformedDeferredAccountSetup = YES;

	[self setupFollowerAutoComplete];
	[self setupStats];
	[self setupBookmarks];
	[self setupTimezone];
}

- (void) setupNotifications
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(signOutNotification:) name:kSignOutNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(postWasUnselectedNotification:) name:kPostWasUnselectedNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showReplyPostNotification:) name:kShowReplyPostNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(closePostingNotification:) name:kClosePostingNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(openMicroblogURLNotification:) name:kOpenMicroblogURLNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(openPhotoURLNotification:) name:kOpenPhotoURLNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(openVideoURLNotification:) name:kOpenVideoURLNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(openAudioURLNotification:) name:kOpenAudioURLNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(promptNewPostWithPhotoNotification:) name:kNewPostWithPhotoNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(openPostingNotification:) name:kOpenPostingNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(postWindowDidCloseNotification:) name:kPostWindowDidCloseNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(photoWindowDidCloseNotification:) name:kPhotoWindowDidCloseNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showAllTagsNotification:) name:kShowTagsNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showLogsNotification:) name:kShowLogsNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showInfoNotification:) name:kShowInfoNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(timezoneDidChangeNotification:) name:NSSystemTimeZoneDidChangeNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(initialHybridLoadDidCompleteNotification:) name:kInitialHybridLoadDidCompleteNotification object:nil];
}

- (void) setupAppearance
{
	[[NSApplication sharedApplication] addObserver:self forKeyPath:@"effectiveAppearance" options:0 context:NULL];
}

- (void) setupFollowerAutoComplete
{
	RFAccount* account = [RFSettings defaultAccount];
	NSString* username = [account username];

	if (username == nil) {
		return;
	}
	username = [username stringByReplacingOccurrencesOfString:@"@" withString:@""];
	
	NSString* path = [NSString stringWithFormat:@"/users/following/%@", [username mb_usernamePathComponent]];
	RFClient* client = [[RFClient alloc] initWithPath:path];
	[client getWithQueryArguments:nil completion:^(UUHttpResponse *response)
	 {
		 // We didn't get a valid response...
		 if (response.httpResponse.statusCode < 200 || response.httpResponse.statusCode > 299)
		 {
			 return;
		 }
		 
		 NSArray* array = response.parsedResponse;
		 if (array && [array isKindOfClass:[NSArray class]])
		 {
			 for (NSDictionary* dictionary in array)
			 {
				 NSString* username = dictionary[@"username"];
				 if (username)
				 {
					 [RFAutoCompleteCache addAutoCompleteString:username];
				 }
			 }
		 }
	 }];
}

- (void) setupBookmarks
{
	RFClient* client = [[RFClient alloc] initWithPath:@"/bookmarks/settings"];
	[client getWithQueryArguments:nil completion:^(UUHttpResponse* response) {
		NSDictionary* info = response.parsedResponse;
		if (info && [info isKindOfClass:[NSDictionary class]]) {
			NSNumber* is_showing_summaries = [info objectForKey:@"is_showing_summaries"];
			[RFSettings setBool:[is_showing_summaries boolValue] forKey:kIsShowingBookmarkSummaries];
		}
	}];
}

- (void) setupTimezone
{
	NSDictionary* info = [NSLocale mb_localeInfoAutoupdating];
	
	NSString* time_format = info[@"time_format"];
	NSString* date_order = info[@"date_order"];
	NSString* date_separator = info[@"date_separator"];

	// we want reverse offset from GMT to match JS
	NSTimeZone* tz = [NSTimeZone localTimeZone];
	NSInteger offset_minutes = -([tz secondsFromGMTForDate:[NSDate date]] / 60);
	
	RFClient* client = [[RFClient alloc] initWithPath:@"/account/timezone"];
	NSDictionary* args = @{
		@"minutes": @(offset_minutes),
		@"format": time_format,
		@"order": date_order,
		@"separator": date_separator
	};
	[client postWithParams:args completion:^(UUHttpResponse* response) {
	}];
}

- (void) observeValueForKeyPath:(nullable NSString *)keyPath ofObject:(nullable id)object change:(nullable NSDictionary<NSKeyValueChangeKey, id> *)change context:(nullable void *)context
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kDarkModeAppearanceDidChangeNotification object:self];
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(dictateNote:)) {
		return [RFSettings boolForKey:kIsUsingAI];
	}
	else if (item.action == @selector(exportWordPress:)) {
		if (![RFSettings isUsingMicroblog]) {
			return NO;
		}
	}
	else if (item.action == @selector(exportBlogArchive:)) {
		if (![RFSettings isUsingMicroblog]) {
			return NO;
		}
	}
	else if (item.action == @selector(exportMarkdown:)) {
		if (![RFSettings isUsingMicroblog]) {
			return NO;
		}
	}
	else if (item.action == @selector(exportDayOne:)) {
		if (![RFSettings isUsingMicroblog]) {
			return NO;
		}
	}
	else if (item.action == @selector(showPreview:)) {
		if ([self.previewController.window isVisible]) {
			[item setState:NSControlStateValueOn];
		}
		else {
			[item setState:NSControlStateValueOff];
		}
	}
	else if (item.action == @selector(newDocument:)) {
		[item setTitle:@"New Post"];
	}
	else if (item.action == @selector(copyLinkOrHTML:)) {
		[item setTitle:@"Copy Link"];
		return NO;
	}

	return YES;
}

#pragma mark -

- (IBAction) newDocument:(id)sender
{
	[self showEditPost:nil];
}

- (IBAction) newPage:(id)sender
{
	BOOL has_hosted = [RFSettings boolForKey:kHasSnippetsBlog];
	NSString* micropub = [RFSettings stringForKey:kExternalMicropubMe];
	NSString* xmlrpc = [RFSettings stringForKey:kExternalBlogEndpoint];
	if (has_hosted || micropub || xmlrpc) {
		RFPostController* controller = [[RFPostController alloc] initWithChannel:@"pages"];
		[self showPostController:controller];
	}
	else {
		NSAlert* alert = [[NSAlert alloc] init];
		[alert addButtonWithTitle:@"OK"];
		[alert setMessageText:@"No hosted or external blog configured."];
		[alert setInformativeText:@"Add a hosted blog on Micro.blog to post to, or sign in to a WordPress or compatible weblog in the preferences window."];
		[alert runModal];
	}
}

- (void) showEditPost:(RFPost *)post
{
	BOOL has_hosted = [RFSettings boolForKey:kHasSnippetsBlog];
	NSString* micropub = [RFSettings stringForKey:kExternalMicropubMe];
	NSString* xmlrpc = [RFSettings stringForKey:kExternalBlogEndpoint];
	if (has_hosted || micropub || xmlrpc) {
		if (post) {
			RFPostWindowController* existing_controller = [self postWindowControllerForPost:post];
			if (existing_controller) {
				if (existing_controller.window.isMiniaturized) {
					[existing_controller.window deminiaturize:nil];
				}
				[existing_controller showWindow:nil];
				[existing_controller.window makeKeyAndOrderFront:nil];
				return;
			}
		}

		RFPostController* controller;
		if (post) {
			controller = [[RFPostController alloc] initWithPost:post];
		}
		else {
			controller = [[RFPostController alloc] init];
		}
		[self showPostController:controller];
	}
	else {
		NSAlert* alert = [[NSAlert alloc] init];
		[alert addButtonWithTitle:@"OK"];
		[alert setMessageText:@"No hosted or external blog configured."];
		[alert setInformativeText:@"Add a hosted blog on Micro.blog to post to, or sign in to a WordPress or compatible weblog in the preferences window."];
		[alert runModal];
	}
}

- (RFPostWindowController *) postWindowControllerForPost:(RFPost *)post
{
	NSString* destination_uid = [RFSettings stringForKey:kCurrentDestinationUID] ?: @"";

	for (RFPostWindowController* window_controller in self.postWindows) {
		RFPostController* post_controller = window_controller.postController;
		RFPost* open_post = post_controller.editingPost;
		if (open_post == nil) {
			continue;
		}

		if ((post.url.length > 0) && [open_post.url isEqualToString:post.url]) {
			return window_controller;
		}

		BOOL is_matching_draft = post.isDraft && open_post.isDraft;
		BOOL is_matching_channel = [post_controller.channel isEqualToString:post.channel];
		BOOL is_matching_destination = [[post_controller currentDestinationUID] isEqualToString:destination_uid];
		if (is_matching_draft && is_matching_channel && is_matching_destination && (post.postID != nil) && [open_post.postID isEqual:post.postID]) {
			return window_controller;
		}
	}

	return nil;
}

- (IBAction) showMainWindow:(id)sender
{
	if (![self.timelineController.window isVisible]) {
		[self.timelineController showWindow:nil];
	}
}

- (IBAction) showPreferences:(id)sender
{
	[self.prefsController showWindow:nil];
}

- (IBAction) newCategory:(id)sender
{
	[self showMainWindow:nil];
	[self.timelineController newCategory:sender];
}

- (IBAction) newBookmark:(id)sender
{
	if (!self.bookmarkController) {
		self.bookmarkController = [[RFBookmarkController alloc] init];
	}
	
	[self.bookmarkController showBookmarkWindow];
}

- (IBAction) newNote:(id)sender
{
	[self showMainWindow:nil];
	[self.timelineController showNotesAndStartNewNote];
}

- (IBAction) dictateNote:(id)sender
{
	if (![RFSettings boolForKey:kIsUsingAI]) {
		return;
	}
	[self showMainWindow:nil];
	[self.timelineController showNotesAndRecordAudioNote];
}

- (IBAction) importBlogArchive:(id)sender
{
	if (self.blogImportController) {
		[self.blogImportController close];
		self.blogImportController = nil;
	}

	NSOpenPanel* panel = [NSOpenPanel openPanel];
	panel.allowedFileTypes = @[ @"bar", @"zip" ];
	NSModalResponse response = [panel runModal];
	if (response == NSModalResponseOK) {
		NSURL* url = panel.URL;
		self.blogImportController = [[MBBlogImportController alloc] initWithFile:url.path];
		[self.blogImportController showWindow:nil];
	}
}

- (IBAction) importInstagram:(id)sender
{
	if (self.instagramController) {
		[self.instagramController close];
		self.instagramController = nil;
	}

	NSOpenPanel* panel = [NSOpenPanel openPanel];
	panel.message = @"Unzip your Instagram \"JSON\" archive download, open the \"your_instagram_activity\" → \"media\" folder, and select the posts_1.json file.";
	panel.allowedFileTypes = @[ @"json" ];
	NSModalResponse response = [panel runModal];
	if (response == NSModalResponseOK) {
		NSURL* url = panel.URL;
		self.instagramController = [[RFInstagramController alloc] initWithFile:url.path];
		[self.instagramController showWindow:nil];
	}
}

- (IBAction) importGlass:(id)sender
{
	if (self.glassController) {
		[self.glassController close];
		self.glassController = nil;
	}

	NSOpenPanel* panel = [NSOpenPanel openPanel];
	panel.message = @"Unzip your Glass archive download and select the un-zipped folder.";
	[panel setCanChooseFiles:NO];
	[panel setCanChooseDirectories:YES];
	[panel setAllowsMultipleSelection:NO];

	NSModalResponse response = [panel runModal];
	if (response == NSModalResponseOK) {
		NSURL* url = panel.URL;
		self.glassController = [[MBGlassController alloc] initWithFile:url.path];
		[self.glassController showWindow:nil];
	}
}

- (IBAction) exportWordPress:(id)sender
{
	self.exportController = [[RFWordPressExportController alloc] init];
	[self.exportController showWindow:nil];
}

- (IBAction) exportBlogArchive:(id)sender
{
	self.exportController = [[RFBarExportController alloc] init];
	[self.exportController showWindow:nil];
}

- (IBAction) exportMarkdown:(id)sender
{
	self.exportController = [[RFMarkdownExportController alloc] init];
	[self.exportController showWindow:nil];
}

- (IBAction) exportDayOne:(id)sender
{
	if ([RFDayOneExportController checkForDayOne]) {
        RFAccount* account = [RFSettings defaultAccount];
        NSString* journalName = @"Default";
        NSString* savedJournalName = [RFSettings stringForKey:kDayOneJournalName account:account];
        NSString* alertDescription = @"Micro.blog will download your posts and add them to the default journal in Day One. To test the import first, create a new Day One journal and move it to the top of your list in Day One's preferences.";
        NSString* alertDescriptionJournal = @"Micro.blog will download your posts and add them to the specified journal in Day One. If the specified journal doesn't exist, create it first or rename the journal in Micro.blog's Preferences window.";

        if (savedJournalName != nil && savedJournalName.length > 0) {
            journalName = savedJournalName;
            alertDescription = alertDescriptionJournal;
        }

        NSString* alertTitle = [NSString stringWithFormat:@"Day One %@ Journal", journalName];

        [NSAlert rf_showTwoButtonAlert:alertTitle message:alertDescription okButton:@"Continue" cancelButton:@"Cancel" completionHandler:^(NSModalResponse returnCode) {
            if (returnCode == 1000) {
                self.exportController = [[RFDayOneExportController alloc] initWithAccount:account];
                [self.exportController showWindow:nil];
            }
        }];
	}
}

- (IBAction) signOut:(id)sender
{
	[RFBlogsController clearCachedDestinations];

	for (RFAccount* a in [RFSettings accounts]) {
		NSString* microblog_username = [RFSettings stringForKey:kAccountUsername account:a];
		NSString* external_username = [RFSettings stringForKey:kExternalBlogUsername account:a];

		[SAMKeychain deletePasswordForService:@"Micro.blog" account:microblog_username];
		[SAMKeychain deletePasswordForService:@"ExternalBlog" account:external_username];
		[SAMKeychain deletePasswordForService:@"MicropubBlog" account:@"default"];

		[RFSettings removeObjectForKey:kAccountUsername account:a];
		[RFSettings removeObjectForKey:kAccountGravatarURL account:a];
		[RFSettings removeObjectForKey:kAccountDefaultSite account:a];

		[RFSettings removeObjectForKey:kHasSnippetsBlog account:a];
		[RFSettings removeObjectForKey:kIsPremium account:a];
		[RFSettings removeObjectForKey:kIsCrosspostingReset account:a];

		[RFSettings removeObjectForKey:kExternalBlogUsername account:a];
		[RFSettings removeObjectForKey:kExternalBlogApp account:a];
		[RFSettings removeObjectForKey:kExternalBlogEndpoint account:a];
		[RFSettings removeObjectForKey:kExternalBlogID account:a];
		[RFSettings removeObjectForKey:kExternalBlogIsPreferred account:a];
		[RFSettings removeObjectForKey:kExternalBlogURL account:a];

		[RFSettings removeObjectForKey:kExternalMicropubMe account:a];
		[RFSettings removeObjectForKey:kExternalMicropubTokenEndpoint account:a];
		[RFSettings removeObjectForKey:kExternalMicropubPostingEndpoint account:a];
		[RFSettings removeObjectForKey:kExternalMicropubMediaEndpoint account:a];
		[RFSettings removeObjectForKey:kExternalMicropubState account:a];

        [RFSettings removeObjectForKey:kDayOneJournalName account:a];
	}
	
	[[NSUserDefaults standardUserDefaults] removeObjectForKey:kCurrentUsername];
	[[NSUserDefaults standardUserDefaults] removeObjectForKey:kAccountUsernames];
	[RFAccount clearCache];

	[[NSNotificationCenter defaultCenter] postNotificationName:kSignOutNotification object:self];
}

- (IBAction) showPreview:(id)sender
{
	if (self.previewController == nil) {
		self.previewController = [[MBPreviewController alloc] init];
		[self.previewController showWindow:nil];
	}
	else {
		if ([self.previewController.window isVisible]) {
			[self.previewController.window orderOut:nil];
		}
		else {
			[self.previewController showWindow:nil];
		}
	}
}

- (IBAction) showAllTags:(id)sender
{
	// also show bookmarks if first time opening window
	if ((self.allTagsController == nil) || ![self.allTagsController.window isVisible]) {
		// and favorites isn't already showing
		if (![self.timelineController isSelectedFavorites]) {
			[self.timelineController showFavorites:nil];
		}
	}
	
	// show tags palette
	[self showAllTags];
}

- (IBAction) showLogs:(id)sender
{
	[self showLogsForPost:nil];
}

- (IBAction) showInfo:(id)sender
{
	[self showInfoWithURL:@"" text:@"" isAI:NO];
}

- (IBAction) showCollections:(id)sender
{
	[self showCollections];
}

#pragma mark -

- (void) signOutNotification:(NSNotification *)notification
{
	[self.timelineController close];
	
	self.welcomeController = [[RFWelcomeController alloc] init];
	[self.welcomeController showWindow:nil];
}

- (void) openPostingNotification:(NSNotification *)notification
{
	RFPost* post = [notification.userInfo objectForKey:kOpenPostingPostKey];
	[self showEditPost:post];
}

- (void) postWindowDidCloseNotification:(NSNotification *)notification
{
	RFPostWindowController* controller = notification.object;
	[self.postWindows removeObject:controller];
}

- (void) photoWindowDidCloseNotification:(NSNotification *)notification
{
	NSWindowController* controller = notification.object;
	[self.photoWindows removeObject:controller];
}

- (void) showAllTagsNotification:(NSNotification *)notification
{
	[self showAllTags:nil];
}

- (void) showLogsNotification:(NSNotification *)notification
{
	[self showLogsForPost:notification.userInfo[kShowLogsPostKey]];
}

- (void) showInfoNotification:(NSNotification *)notification
{
	NSString* url = [notification.userInfo objectForKey:kInfoURLKey];
	NSString* text = [notification.userInfo objectForKey:kInfoTextKey];
	NSNumber* is_ai = [notification.userInfo objectForKey:kInfoAIKey];

	[self showInfoWithURL:url text:text isAI:[is_ai boolValue]];
}

- (void) timezoneDidChangeNotification:(NSNotification *)notification
{
	[self setupTimezone];
}

- (void) initialHybridLoadDidCompleteNotification:(NSNotification *)notification
{
	RFDispatchMainAsync(^{
		[self performDeferredLaunchSetup];
		[self performDeferredAccountSetup];
	});
}

- (void) postWasUnselectedNotification:(NSNotification *)notification
{
//	NSString* post_id = [notification.userInfo objectForKey:kShowReplyPostIDKey];
//	[self.timelineController setSelected:NO withPostID:post_id];	
}

- (void) showPhotoWithURL:(NSString *)photoURL altText:(NSString *)photoAlt allowCopy:(BOOL)allowCopy
{
	RFPhotoZoomController* controller = [[RFPhotoZoomController alloc] initWithURL:photoURL altText:photoAlt allowCopy:allowCopy];
	[controller showWindow:nil];
	[self.photoWindows addObject:controller];
}

- (void) showVideoWithURL:(NSString *)videoURL
{
	MBVideoZoomController* controller = [[MBVideoZoomController alloc] initWithURL:videoURL];
	[controller showWindow:nil];
	[self.photoWindows addObject:controller];
}

- (void) showReplyPostNotification:(NSNotification *)notification
{
	NSString* post_id = [notification.userInfo objectForKey:kShowReplyPostIDKey];
	NSString* username = [notification.userInfo objectForKey:kShowReplyPostUsernameKey];

	[self showReplyWithPostID:post_id username:username];
}

- (void) closePostingNotification:(NSNotification *)notification
{
	[self.timelineController performClose:nil];
}

- (void) openMicroblogURLNotification:(NSNotification *)notification
{
	NSURL* url = [notification.userInfo objectForKey:kOpenMicroblogURLKey];
	[self handleURLs:@[ url ]];
}

- (void) openPhotoURLNotification:(NSNotification *)notification
{
	NSURL* url = [notification.userInfo objectForKey:kOpenPhotoURLKey];
	NSString* alt = [notification.userInfo objectForKey:kOpenPhotoAltKey];
	BOOL allow_copy = [[notification.userInfo objectForKey:kOpenPhotoAllowCopyKey] boolValue];
	[self showPhotoWithURL:url.absoluteString altText:alt allowCopy:allow_copy];
}

- (void) openVideoURLNotification:(NSNotification *)notification
{
	NSURL* url = [notification.userInfo objectForKey:kOpenVideoURLKey];
	[self showVideoWithURL:url.absoluteString];
}

- (void) openAudioURLNotification:(NSNotification *)notification
{
	NSURL* url = [notification.userInfo objectForKey:kOpenAudioURLKey];
	MBAudioPreviewController* controller = [[MBAudioPreviewController alloc] initWithURL:url];
	[self.photoWindows addObject:controller];
	[controller showWindow:nil];
}

- (void) promptNewPostWithPhotoNotification:(NSNotification *)notification
{
	NSString* url = [notification.userInfo objectForKey:kNewPostWithPhotoURLKey];
	NSString* poster_url = [notification.userInfo objectForKey:kNewPostWithPhotoPosterKey];
	NSString* alt = [notification.userInfo objectForKey:kNewPostWithPhotoAltKey];
	NSInteger width = [[notification.userInfo objectForKey:kNewPostWithPhotoWidthKey] integerValue];
	NSInteger height = [[notification.userInfo objectForKey:kNewPostWithPhotoHeightKey] integerValue];

	[self promptNewPostWithPhotoURL:url poster:poster_url altText:alt width:width height:height];
}

- (void) promptNewPostWithPhotoURL:(NSString *)url poster:(NSString *)posterURL altText:(NSString *)altText width:(NSInteger)width height:(NSInteger)height
{
	RFUpload* upload = [[RFUpload alloc] initWithURL:url];
	upload.poster_url = posterURL;
	upload.width = width;
	upload.height = height;
	
	if ([upload isPhoto]) {
		// make reference to already-uploaded photo
		RFPhoto* new_photo = [[RFPhoto alloc] init];
		new_photo.publishedURL = url;
		new_photo.altText = altText;
		new_photo.isUndeletable = YES;
		
		[self showPostWithPhoto:new_photo];
	}
	else {
		// if not a photo, use HTML tag
		[upload ensureDimensionsWithCompletion:^{
			NSString* s = [upload htmlTag];
			[self showPostWithText:s];
		}];
	}
}

- (void) showConversationWithPostID:(NSString *)postID
{
	[self.timelineController showConversationWithPostID:postID];
}

- (void) showProfileWithUsername:(NSString *)username
{
	[self.timelineController showProfileWithUsername:username];
}

- (void) showTimelineAfterSignIn
{
	[self.welcomeController close];
	self.welcomeController = nil;
	
	if (self.timelineController == nil) {
		self.timelineController = [[RFTimelineController alloc] init];
	}
	
	[self.timelineController showWindow:nil];
}

- (void) verifyAppToken:(NSString *)token
{
	[self verifyAppToken:token showTimelineOnSuccess:YES];
}

- (void) verifyAppToken:(NSString *)token showTimelineOnSuccess:(BOOL)showTimelineOnSuccess
{
	NSUInteger ai_request_id = self.prefsController.aiSettingsRequestID;
	RFClient* client = [[RFClient alloc] initWithPath:@"/account/verify"];
	NSDictionary* args = @{
		@"token": token
	};
	[client postWithParams:args completion:^(UUHttpResponse* response) {
		NSInteger status = response.httpResponse.statusCode;
		BOOL http_success = !response.httpError && (status >= 200) && (status < 300);
		NSDictionary* info = http_success ? [RFAccount accountInfoFromVerificationResponse:response.parsedResponse] : nil;
		if (info == nil) {
			// The timeline shows its own sign-in prompt on launch.
			if (showTimelineOnSuccess) {
				RFDispatchMainAsync(^{
					[self showSignInError];
				});
			}
			return;
		}

		dispatch_async(dispatch_get_main_queue(), ^{
			RFAccount* a = [[RFAccount alloc] init];
			a.username = info[@"username"];
			NSString* verified_token = [info[@"token"] length] ? info[@"token"] : token;
			if (![RFSettings saveVerifiedToken:verified_token forUsername:a.username replacingToken:showTimelineOnSuccess ? nil : token]) {
				if (showTimelineOnSuccess) {
					[NSAlert rf_showOneButtonAlert:@"Unable to Save Sign-In" message:@"Micro.blog could not save your account in the keychain. Please try signing in again." button:@"OK" completionHandler:NULL];
				}
				return;
			}
			[RFSettings addAccount:a];
			NSDictionary* string_settings = @{ @"full_name": kAccountFullName, @"username": kAccountUsername, @"default_site": kAccountDefaultSite, @"email": kAccountEmail, @"gravatar_url": kAccountGravatarURL };
			for (NSString* key in string_settings) {
				if (info[key]) {
					[RFSettings setString:info[key] forKey:string_settings[key] account:a];
				}
			}
			NSDictionary* boolean_settings = @{ @"has_site": kHasSnippetsBlog, @"is_premium": kIsPremium };
			for (NSString* key in boolean_settings) {
				if (info[key]) {
					[RFSettings setBool:[info[key] boolValue] forKey:boolean_settings[key] account:a];
				}
			}
			// A newer request in Preferences takes precedence over launch verification.
			if (showTimelineOnSuccess || ai_request_id == self.prefsController.aiSettingsRequestID) {
				if (info[@"is_using_ai"]) {
					[RFSettings setBool:[info[@"is_using_ai"] boolValue] forKey:kIsUsingAI account:a];
				}
				// The server omits the flag once any service is reauthorized.
				[RFSettings setBool:[info[@"is_crossposting_reset"] boolValue] forKey:kIsCrosspostingReset account:a];
			}
			if (showTimelineOnSuccess || ![verified_token isEqualToString:token]) {
				[self.timelineController retrySignInForAccount:a];
			}
			if (showTimelineOnSuccess) {
				[self.prefsController recordAIRefreshForUsername:a.username];
				[self showTimelineAfterSignIn];
				if (self.hasPerformedDeferredAccountSetup) {
					[self setupBookmarks];
					[self setupTimezone];
				}
			}
			[[NSNotificationCenter defaultCenter] postNotificationName:kRefreshAccountsNotification object:self];
		});
	}];
}

- (void) showMicropubWithURL:(NSString *)url
{
	NSString* code = [[url uuFindQueryStringArg:@"code"] uuUrlDecoded];
	NSString* state = [[url uuFindQueryStringArg:@"state"] uuUrlDecoded];
	NSString* me = [[url uuFindQueryStringArg:@"me"] uuUrlDecoded];

	if (!code || !state || !me) {
		NSString* msg = [NSString stringWithFormat:@"Authorization \"code\", \"state\", or \"me\" parameters were missing."];
		[NSAlert rf_showOneButtonAlert:@"Micropub Error" message:msg button:@"OK" completionHandler:NULL];
		return;
	}
	
	NSString* saved_state = [RFSettings stringForKey:kExternalMicropubState];
	NSString* saved_endpoint = [RFSettings stringForKey:kExternalMicropubTokenEndpoint];
	
	if (![state isEqualToString:saved_state]) {
		[NSAlert rf_showOneButtonAlert:@"Micropub Error" message:@"Authorization state did not match." button:@"OK" completionHandler:NULL];
	}
	else {
		NSDictionary* info = @{
			@"grant_type": @"authorization_code",
			@"me": me,
			@"code": code,
			@"redirect_uri": @"https://micro.blog/micropub/redirect",
			@"client_id": @"https://micro.blog/",
			@"state": state
		};
		
		RFMicropub* mp = [[RFMicropub alloc] initWithURL:saved_endpoint];
		[mp postWithParams:info completion:^(UUHttpResponse* response) {
			RFDispatchMain (^{
				if ([response.parsedResponse isKindOfClass:[NSString class]]) {
					NSString* msg = response.parsedResponse;
					if (msg.length > 200) {
						msg = @"";
					}
					[NSAlert rf_showOneButtonAlert:@"Micropub Error" message:msg button:@"OK" completionHandler:NULL];
				}
				else {
					NSString* access_token = [response.parsedResponse objectForKey:@"access_token"];
					if (access_token == nil) {
						NSString* msg = [response.parsedResponse objectForKey:@"error_description"];
						[NSAlert rf_showOneButtonAlert:@"Micropub Error" message:msg button:@"OK" completionHandler:NULL];
					}
					else {
						[RFSettings setString:me forKey:kExternalMicropubMe];
						[RFSettings setBool:YES forKey:kExternalBlogIsPreferred];
						[SAMKeychain setPassword:access_token forService:@"ExternalMicropub" account:@"default"];
					}
					
					[self.prefsController showMessage:@"Micropub API settings have been updated."];
				}
			});
		}];
	}
}

- (void) showNewBookmarkWithURL:(NSString *)url
{
	if (!self.bookmarkController) {
		self.bookmarkController = [[RFBookmarkController alloc] initWithURL:url];
	}
	
	[self.bookmarkController showBookmarkWindowWithURL:url];
}

- (void) editTagsWithBookmarkID:(NSString *)bookmarkID
{
	self.editTagsController = [[MBEditTagsController alloc] initWithBookmarkID:bookmarkID];
	[self.timelineController.window beginSheet:self.editTagsController.window completionHandler:^(NSModalResponse returnCode) {
		self.editTagsController = nil;
	}];
}

- (void) showPostController:(RFPostController *)controller
{
	RFPostWindowController* window_controller = [[RFPostWindowController alloc] initWithPostController:controller];
	[window_controller showWindow:nil];
	[self.postWindows addObject:window_controller];
}

- (void) showPostWithMarkdown:(NSString *)markdown
{
	// Dock drops can arrive before applicationDidFinishLaunching: builds the window list.
	if (!self.postWindows) {
		if (!self.pendingMarkdown) {
			self.pendingMarkdown = [NSMutableArray array];
		}
		[self.pendingMarkdown addObject:markdown];
		return;
	}

	NSString* body = markdown;
	NSString* title = @"";
	NSUInteger line_end, contents_end;
	[body getLineStart:NULL end:&line_end contentsEnd:&contents_end forRange:NSMakeRange(0, 0)];
	NSRegularExpression* heading = [NSRegularExpression regularExpressionWithPattern:@"^#{1,6}[\\t ]+(.+?)(?:[\\t ]+#+)?[\\t ]*$" options:0 error:NULL];
	NSTextCheckingResult* match = [heading firstMatchInString:body options:0 range:NSMakeRange(0, contents_end)];
	if (match) {
		title = [[body substringWithRange:[match rangeAtIndex:1]] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		if (title.length) {
			body = [body substringFromIndex:line_end];
			NSRange start = [body rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet.invertedSet];
			body = start.location == NSNotFound ? @"" : [body substringFromIndex:start.location];
		}
	}
	[self showPostWithText:body title:title];
}

- (void) showPostWithText:(NSString *)text
{
	[self showPostWithText:text title:nil];
}

- (void) showPostWithText:(NSString *)text title:(NSString *)title
{
	RFPostController* controller = [[RFPostController alloc] initWithText:text];
	controller.initialTitle = title;
	[self showPostController:controller];
}

- (void) showPostWithPhoto:(RFPhoto *)photo
{
	RFPostController* controller = [[RFPostController alloc] initWithPhoto:photo];
	[self showPostController:controller];
}

- (void) showReplyWithPostID:(NSString *)postID username:(NSString *)username
{
	RFPostController* controller = [[RFPostController alloc] initWithPostID:postID username:username];
	[self showPostController:controller];
}

- (void) showAllTags
{
	if (self.allTagsController == nil) {
		self.allTagsController = [[MBAllTagsController alloc] init];
	}
	[self.allTagsController showWindow:nil];
}

- (void) showLogsForPost:(RFPost *)post
{
	if (self.logsController == nil) {
		self.logsController = [[MBLogsController alloc] init];
	}
	[self.logsController showWindow:nil];
	[self.logsController refreshForPost:post];
}

- (void) showInfoWithURL:(NSString *)url text:(NSString *)text isAI:(BOOL)isAI
{
	if (self.infoController == nil) {
		self.infoController = [[MBInfoController alloc] init];
	}
	
	[self.infoController setupWithURL:url text:text isAI:isAI];
	[self.infoController showWindow:nil];
}

- (void) showCollections
{
	if (self.collectionsController == nil) {
		self.collectionsController = [[MBCollectionsController alloc] init];
		[self.collectionsController showWindow:nil];
	}
	else {
		[self.collectionsController showWindow:nil];
		[self.collectionsController refresh];
	}
}

- (void) showSignInError
{
	NSString* msg = @"Micro.blog couldn’t verify your account. You can try again in your browser.";
	[NSAlert rf_showTwoButtonAlert:@"Unable to Sign In" message:msg okButton:@"Try Again" cancelButton:@"Cancel" completionHandler:^(NSModalResponse returnCode) {
		if (returnCode == NSAlertFirstButtonReturn) {
			[[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://micro.blog/account/mac"]];
		}
	}];
}

- (IBAction) showAbout:(id)sender
{
	if (self.aboutController == nil) {
		self.aboutController = [[MBAboutController alloc] init];
	}
	
	[self.aboutController showWindow:nil];
}

@end
