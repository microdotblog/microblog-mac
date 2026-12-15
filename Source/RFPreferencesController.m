//
//  RFPreferencesController.m
//  Snippets
//
//  Created by Manton Reece on 10/12/17.
//  Copyright © 2017 Riverfold Software. All rights reserved.
//

#import "RFPreferencesController.h"

#import "RFConstants.h"
#import "RFAccount.h"
#import "RFAccountCell.h"
#import "RFSettings.h"
#import "RFMacros.h"
#import "RFXMLLinkParser.h"
#import "RFXMLRPCRequest.h"
#import "RFXMLRPCParser.h"
#import "RFWordpressController.h"
#import "RFClient.h"
#import "MBRobotsController.h"
#import "MBRobotsModel.h"
#import "NSString+Extras.h"
#import "UUHttpSession.h"
#import "UUString.h"
#import "SAMKeychain.h"
#import "NSAlert+Extras.h"
#import "NSError+Extras.h"
#import <CoreImage/CoreImage.h>

static CGFloat const kToolbarHeight = 82;
static NSString* const kAccountCellIdentifier = @"AccountCell";
static double const kBytesPerGB = 1024.0 * 1024.0 * 1024.0;
static NSTimeInterval const kAISettingsRefreshInterval = 5 * 60;

@interface MBLinkTextField : NSTextField

- (void) enumerateLinkRectsUsingBlock:(void (^)(NSRect linkRect, id link, BOOL* stop))block;

@end

@implementation MBLinkTextField

- (void) mouseDown:(NSEvent *)event
{
	NSPoint click_point = [self convertPoint:event.locationInWindow fromView:nil];
	__block id clicked_link = nil;
	[self enumerateLinkRectsUsingBlock:^(NSRect linkRect, id link, BOOL* stop) {
		if (NSPointInRect(click_point, linkRect)) {
			clicked_link = link;
			*stop = YES;
		}
	}];

	if (clicked_link) {
		NSURL* url = [clicked_link isKindOfClass:[NSURL class]] ? clicked_link : [NSURL URLWithString:[clicked_link description]];
		if (url) {
			[[NSWorkspace sharedWorkspace] openURL:url];
		}
	}
	else {
		[super mouseDown:event];
	}
}

- (void) resetCursorRects
{
	[super resetCursorRects];
	[self enumerateLinkRectsUsingBlock:^(NSRect linkRect, id link, BOOL* stop) {
		[self addCursorRect:linkRect cursor:[NSCursor pointingHandCursor]];
	}];
}

- (void) enumerateLinkRectsUsingBlock:(void (^)(NSRect linkRect, id link, BOOL* stop))block
{
	NSAttributedString* text = self.attributedStringValue;
	NSRect text_rect = [self.cell titleRectForBounds:self.bounds];

	NSTextStorage* text_storage = [[NSTextStorage alloc] initWithAttributedString:text];
	NSLayoutManager* layout_manager = [[NSLayoutManager alloc] init];
	NSTextContainer* text_container = [[NSTextContainer alloc] initWithContainerSize:text_rect.size];
	text_container.lineFragmentPadding = 0.0;
	text_container.lineBreakMode = self.cell.lineBreakMode;
	[text_storage addLayoutManager:layout_manager];
	[layout_manager addTextContainer:text_container];
	[layout_manager ensureLayoutForTextContainer:text_container];

	[text enumerateAttribute:NSLinkAttributeName inRange:NSMakeRange(0, text.length) options:0 usingBlock:^(id link, NSRange range, BOOL* attribute_stop) {
		if (!link) {
			return;
		}

		NSRange glyph_range = [layout_manager glyphRangeForCharacterRange:range actualCharacterRange:NULL];
		[layout_manager enumerateEnclosingRectsForGlyphRange:glyph_range withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0) inTextContainer:text_container usingBlock:^(NSRect rect, BOOL* rect_stop) {
			NSRect link_rect = rect;
			link_rect.origin.x += NSMinX(text_rect);
			if (self.isFlipped) {
				link_rect.origin.y += NSMinY(text_rect);
			}
			else {
				link_rect.origin.y = NSMaxY(text_rect) - NSMaxY(rect);
			}

			BOOL stop = NO;
			block(link_rect, link, &stop);
			if (stop) {
				*rect_stop = YES;
				*attribute_stop = YES;
			}
		}];
	}];
}

@end

@interface RFPreferencesController ()

@property (strong, nonatomic) MBRobotsController* robotsController;
@property (assign, nonatomic) BOOL isRobotsMachineSupported;
@property (assign, nonatomic, readwrite) NSUInteger aiSettingsRequestID;
@property (strong, nonatomic) NSMutableDictionary* pendingAISettings;
@property (strong, nonatomic) NSMutableDictionary* lastAIRefreshDates;

@end

@implementation RFPreferencesController

- (instancetype) init
{
	self = [super initWithWindowNibName:@"Preferences"];
	if (self) {
		self.pendingAISettings = [NSMutableDictionary dictionary];
		self.lastAIRefreshDates = [NSMutableDictionary dictionary];
		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(switchAccountNotification:) name:kSwitchAccountNotification object:nil];
	}
	
	return self;
}

- (void) dealloc
{
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void) windowDidLoad
{
	[super windowDidLoad];
	
	[self setupToolbar];
	[self setupAccounts];
	[self setupTextPopup];
	[self setupNotifications];
	[self setupCollectionView];
	[self selectFirstAccount];
	
	[self setupWebsiteField];
	[self setupDayOneField];
	[self setupNotesCheckboxes];
	[self setupBackupCheckboxes];
	[self setupBackupRecentsPopup];
	[self setupBackupProgressBar];
	[self setupBackupBarHelpField];
	[self setupRobotsSettings];

	[self updateRadioButtons];
	[self updateMenus];

	[self hideMessage];
	[self hideWordPressMenus];
	
	[self showGeneralPane:nil];
}

- (void) windowDidBecomeKeyNotification:(NSNotification *)notification
{
	[self loadCategories];
	if (self.hasShownWindow) {
		[self refreshAccounts];
	}
	else {
		self.hasShownWindow = YES;
	}
}

- (void) appDidBecomeActiveNotification:(NSNotification *)notification
{
	if (!self.window.isVisible || self.robotsPane.hidden) {
		return;
	}
	[self updateRobotsSettingsIfAllowed];
}

- (void) switchAccountNotification:(NSNotification *)notification
{
	// Let the timeline finish switching the default account first.
	RFDispatchMainAsync(^{
		if (self.isWindowLoaded) {
			[self setupRobotsGlobalSettings];
			if (self.window.isVisible && !self.robotsPane.hidden) {
				[self refreshAccountSettingsFromServer];
				return;
			}
		}
		[self refreshAccountSettingsIfNeeded];
	});
}

- (void) removeAccountNotification:(NSNotification *)notification
{
	RFAccount* a = self.selectedAccount;
	
	NSAlert* sheet = [[NSAlert alloc] init];
	sheet.messageText = [NSString stringWithFormat:@"Remove @%@?", a.username];
	sheet.informativeText = @"This account will be removed from the application. You can add it back later by clicking \"+\".";
	[sheet addButtonWithTitle:@"Remove"];
	[sheet addButtonWithTitle:@"Cancel"];
	[sheet beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse returnCode) {
		if (returnCode == 1000) {
			[RFSettings removeAccount:a];
			[[NSNotificationCenter defaultCenter] postNotificationName:kRefreshAccountsNotification object:self];
		}
	}];
}

- (void) refreshAccountsNotification:(NSNotification *)notification
{
	[self refreshAccounts];
}

- (void) setupToolbar
{
	[self.toolbar setSelectedItemIdentifier:@"General"];
}

- (void) setupAccounts
{
	self.accounts = [RFSettings accounts];
	
	RFAccount* blank_a = [[RFAccount alloc] init];
	blank_a.username = @"";
	self.accounts = [self.accounts arrayByAddingObject:blank_a];
}

- (void) setupWebsiteField
{
	self.websiteReturnButton.alphaValue = 0.0;
	self.websiteField.delegate = self;
	
	NSString* s = [RFSettings stringForKey:kExternalBlogURL account:self.selectedAccount];
	if (s) {
		self.websiteField.stringValue = s;
	}
	else {
		self.websiteField.stringValue = @"";
	}
}

- (void) setupTextPopup
{
	for (NSMenuItem* item in self.textSizePopup.menu.itemArray) {
		if ([item.title isEqualToString:@"Tiny"]) {
			item.tag = kTextSizeTiny;
		}
		else if ([item.title isEqualToString:@"Small"]) {
			item.tag = kTextSizeSmall;
		}
		else if ([item.title isEqualToString:@"Medium"]) {
			item.tag = kTextSizeMedium;
		}
		else if ([item.title isEqualToString:@"Large"]) {
			item.tag = kTextSizeLarge;
		}
		else if ([item.title isEqualToString:@"Huge"]) {
			item.tag = kTextSizeHuge;
		}
	}

	NSInteger text_size = [[NSUserDefaults standardUserDefaults] integerForKey:kTextSizePrefKey];
	[self.textSizePopup selectItemWithTag:text_size];
}

- (void) setupNotifications
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(windowDidBecomeKeyNotification:) name:NSWindowDidBecomeKeyNotification object:self.window];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appDidBecomeActiveNotification:) name:NSApplicationDidBecomeActiveNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(removeAccountNotification:) name:kRemoveAccountNotification object:self.accountsCollectionView];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshAccountsNotification:) name:kRefreshAccountsNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(backupDidUpdateNotification:) name:kBackupDidUpdateNotification object:nil];
}

- (void) setupBackupProgressBar
{
	self.backupProgressBar.hidden = YES;
	self.backupProgressBar.indeterminate = NO;
	self.backupProgressBar.minValue = 0.0;
	self.backupProgressBar.maxValue = 1.0;
	self.backupProgressBar.doubleValue = 0.0;
	self.backupStatusField.hidden = YES;
	self.backupCancelButton.hidden = YES;
}

- (void) setupBackupBarHelpField
{
	NSMutableAttributedString* help_text = [self.backupBarHelpField.attributedStringValue mutableCopy];
	NSRange link_range = [help_text.string rangeOfString:@"blogarchive.org"];
	if (link_range.location != NSNotFound) {
		NSURL* link_url = [NSURL URLWithString:@"https://blogarchive.org/"];
		NSDictionary* link_attributes = @{
			NSLinkAttributeName: link_url,
			NSForegroundColorAttributeName: [NSColor linkColor],
			NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle)
		};
		[help_text addAttributes:link_attributes range:link_range];
		self.backupBarHelpField.allowsEditingTextAttributes = NO;
		self.backupBarHelpField.selectable = NO;
		self.backupBarHelpField.attributedStringValue = help_text;
		[self.backupBarHelpField.window invalidateCursorRectsForView:self.backupBarHelpField];
	}
}

- (void) setupRobotsSettings
{
	self.robotsController = [[MBRobotsController alloc] init];

	BOOL is_enabled = [[NSUserDefaults standardUserDefaults] boolForKey:kUseLocalAIModelsPrefKey];

	if (is_enabled && ![MBRobotsModel isLocalModelAvailable]) {
		is_enabled = NO;
		[[NSUserDefaults standardUserDefaults] setBool:NO forKey:kUseLocalAIModelsPrefKey];
	}

	self.robotsCheckbox.state = is_enabled ? NSControlStateValueOn : NSControlStateValueOff;
	if (is_enabled) {
		self.isRobotsMachineSupported = YES;
		[self updateRobotsStatusForEnabledModel];
	}
	else {
		[self updateRobotsSettings];
	}
	[self setupRobotsGlobalSettings];
	[self hideRobotsDownloadProgress];

	if ([MBRobotsModel isLocalModelEnabled]) {
		[MBRobotsModel preloadModelWithCompletion:^(BOOL success) {
			if (!success) {
				NSLog(@"Local AI model preload failed.");
			}
		}];
	}
}

- (void) setupRobotsGlobalSettings
{
	RFAccount* account = [RFSettings defaultAccount];
	NSNumber* pending = self.pendingAISettings[account.username ?: @""];
	BOOL confirmed = account.username.length > 0 && [RFSettings boolForKey:kIsUsingAI account:account];
	BOOL is_using_ai = pending ? pending.boolValue : confirmed;
	self.robotsGlobalCheckbox.state = is_using_ai ? NSControlStateValueOn : NSControlStateValueOff;
	self.robotsGlobalCheckbox.enabled = (account.username.length > 0 && !pending);
	self.robotsGlobalSpinner.hidden = !pending;
	if (pending) {
		[self.robotsGlobalSpinner startAnimation:nil];
	}
	else {
		[self.robotsGlobalSpinner stopAnimation:nil];
	}

	// The local preference and downloaded files belong to this Mac, across accounts.
	if (!confirmed && self.robotsCheckbox.state == NSControlStateValueOn) {
		[self.robotsController cancelDownload];
		[self hideRobotsDownloadProgress];
		[MBRobotsModel unloadModel];
	}
	BOOL use_local = self.robotsController.isDownloading || [[NSUserDefaults standardUserDefaults] boolForKey:kUseLocalAIModelsPrefKey];
	self.robotsCheckbox.state = (confirmed && use_local) ? NSControlStateValueOn : NSControlStateValueOff;
	[self updateLocalAICheckboxEnabled];
}

- (void) updateLocalAICheckboxEnabled
{
	self.robotsCheckbox.enabled = self.isRobotsMachineSupported && self.robotsGlobalCheckbox.enabled && self.robotsGlobalCheckbox.state == NSControlStateValueOn;
}

- (void) recordAIRefreshForUsername:(NSString *)username
{
	self.lastAIRefreshDates[username] = [NSDate date];
}

- (void) refreshAccountSettingsIfNeeded
{
	NSString* username = [RFSettings defaultAccount].username;
	if (username.length == 0) {
		return;
	}

	NSDate* last_refresh = self.lastAIRefreshDates[username];
	// Returning from the browser may have resolved a cross-posting reset.
	if (last_refresh && -last_refresh.timeIntervalSinceNow < kAISettingsRefreshInterval && ![RFSettings boolForKey:kIsCrosspostingReset]) {
		return;
	}

	[self refreshAccountSettingsFromServer];
}

- (void) refreshAccountSettingsFromServer
{
	RFAccount* account = [RFSettings defaultAccount];
	NSString* username = account.username;
	if (username.length == 0 || self.pendingAISettings[username]) {
		return;
	}

	NSString* token = [SAMKeychain passwordForService:@"Micro.blog" account:username];
	if (token.length == 0) {
		return;
	}

	// Count attempts so switching apps during a slow or failed request can't trigger a burst.
	[self recordAIRefreshForUsername:username];
	NSUInteger request_id = ++self.aiSettingsRequestID;
	RFClient* client = [[RFClient alloc] initWithPath:@"/account/verify"];
	NSDictionary* args = @{
		@"token": token
	};
	[client postWithParams:args completion:^(UUHttpResponse* response) {
		NSInteger status = response.httpResponse.statusCode;
		if (response.httpError || status < 200 || status >= 300) {
			return;
		}
		NSDictionary* info = [RFAccount accountInfoFromVerificationResponse:response.parsedResponse];
		if (![info[@"username"] isEqualToString:username]) {
			return;
		}

		RFDispatchMainAsync(^{
			NSString* verified_token = [info[@"token"] length] ? info[@"token"] : token;
			if (![RFSettings saveVerifiedToken:verified_token forUsername:username replacingToken:token]) {
				return;
			}
			if (request_id != self.aiSettingsRequestID || ![username isEqualToString:[RFSettings defaultAccount].username]) {
				return;
			}

			NSNumber* is_using_ai = info[@"is_using_ai"];
			BOOL ai_changed = is_using_ai && is_using_ai.boolValue != [RFSettings boolForKey:kIsUsingAI account:account];
			BOOL reset = [info[@"is_crossposting_reset"] boolValue];
			BOOL reset_changed = reset != [RFSettings boolForKey:kIsCrosspostingReset account:account];
			if (ai_changed) {
				[RFSettings setBool:is_using_ai.boolValue forKey:kIsUsingAI account:account];
			}
			if (reset_changed) {
				[RFSettings setBool:reset forKey:kIsCrosspostingReset account:account];
			}
			if (ai_changed || reset_changed) {
				[[NSNotificationCenter defaultCenter] postNotificationName:kRefreshAccountsNotification object:self];
			}
		});
	}];
}

- (void) setupBackupRecentsPopup
{
	for (NSMenuItem* item in self.backupRecentsPopup.menu.itemArray) {
		item.tag = item.title.integerValue;
	}
	
	NSInteger backups_to_keep = [[NSUserDefaults standardUserDefaults] integerForKey:kBackupsToKeepPrefKey];
	if (backups_to_keep < 1) {
		backups_to_keep = kDefaultBackupsToKeep;
	}
	[self.backupRecentsPopup selectItemWithTag:backups_to_keep];
}

#pragma mark -

- (IBAction) testPrompt:(id)sender
{
	[MBRobotsModel runPrompt:@"What color is the sky?" completion:^(NSString* result) {
		NSLog(@"answer: %@", result);
	}];
}

- (void) updateBackupRecentsEnabled
{
	BOOL is_enabled = [[NSUserDefaults standardUserDefaults] boolForKey:kSaveBackupsToFolderPrefKey];
	self.backupRecentsField.enabled = is_enabled;
	self.backupRecentsPopup.enabled = is_enabled;
}

- (NSString *) localizedBackupDateString:(NSDate *)date
{
	NSDateFormatter* formatter = [[NSDateFormatter alloc] init];
	formatter.dateStyle = NSDateFormatterShortStyle;
	formatter.timeStyle = NSDateFormatterShortStyle;
	return [formatter stringFromDate:date];
}

- (void) updateBackupDateField
{
	NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
	NSDate* last_backup = [defaults objectForKey:kLastBackupDatePrefKey];
	BOOL has_last_backup = [last_backup isKindOfClass:[NSDate class]];
	BOOL is_enabled = [defaults boolForKey:kSaveBackupsToFolderPrefKey];
	self.backupDateField.hidden = !has_last_backup && !is_enabled;

	if (has_last_backup) {
		self.backupDateField.stringValue = [NSString stringWithFormat:@"Last backup: %@", [self localizedBackupDateString:last_backup]];
	}
	else {
		NSDate* next_backup = [NSDate dateWithTimeIntervalSinceNow:kInitialBackupTimerInterval];
		self.backupDateField.stringValue = [NSString stringWithFormat:@"Next backup: %@", [self localizedBackupDateString:next_backup]];
	}
}

- (void) updateBackupStatus:(NSString *)status
{
	BOOL is_in_progress = [[NSUserDefaults standardUserDefaults] boolForKey:kBackupInProgressPrefKey];
	NSString* current_status = status;
	if (current_status.length == 0) {
		current_status = [[NSUserDefaults standardUserDefaults] stringForKey:kBackupStatusTextPrefKey];
	}
	if (current_status.length == 0) {
		current_status = @"Starting backup...";
	}

	self.backupStatusField.hidden = !is_in_progress;
	self.backupCancelButton.hidden = !is_in_progress;
	if (is_in_progress) {
		self.backupStatusField.stringValue = current_status;
	}
}

- (void) updateBackupProgressBarWithProgress:(NSNumber *)progress status:(NSString *)status
{
	BOOL is_in_progress = [[NSUserDefaults standardUserDefaults] boolForKey:kBackupInProgressPrefKey];
	[self updateBackupStatus:status];

	if (!is_in_progress) {
		self.backupProgressBar.hidden = YES;
		self.backupProgressBar.doubleValue = 0.0;
		return;
	}

	BOOL is_starting = [[NSUserDefaults standardUserDefaults] boolForKey:kBackupProgressStartingPrefKey];
	if (is_starting) {
		self.backupProgressBar.hidden = NO;
		self.backupProgressBar.indeterminate = YES;
		[self.backupProgressBar startAnimation:nil];
		return;
	}

	self.backupProgressBar.indeterminate = NO;
	[self.backupProgressBar stopAnimation:nil];

	if (progress == nil) {
		return;
	}

	self.backupProgressBar.hidden = NO;
	self.backupProgressBar.doubleValue = progress.doubleValue;

	if (progress.doubleValue >= 1.0) {
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			self.backupProgressBar.hidden = YES;
			self.backupProgressBar.doubleValue = 0.0;
			self.backupStatusField.hidden = YES;
			self.backupCancelButton.hidden = YES;
		});
	}
}

- (void) setupCollectionView
{
	self.accountsCollectionView.delegate = self;
	self.accountsCollectionView.dataSource = self;
	
	[self.accountsCollectionView registerNib:[[NSNib alloc] initWithNibNamed:@"AccountCell" bundle:nil] forItemWithIdentifier:kAccountCellIdentifier];
}

- (void) setupBackupCheckboxes
{
	NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
	
	if ([defaults boolForKey:kSaveBackupsToFolderPrefKey]) {
		[self.backupFolderCheckbox setState:NSControlStateValueOn];
	}
	else {
		[self.backupFolderCheckbox setState:NSControlStateValueOff];
	}
	
	[self updateBackupRecentsEnabled];
}

- (void) setupNotesCheckboxes
{
	NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
	
	if ([defaults boolForKey:kSaveNotesToFolderPrefKey]) {
		[self.notesFolderCheckbox setState:NSControlStateValueOn];
	}
	else {
		[self.notesFolderCheckbox setState:NSControlStateValueOff];
	}
	
	if ([defaults boolForKey:kSaveKeyToCloudPrefKey]) {
		[self.notesCloudCheckbox setState:NSControlStateValueOn];
	}
	else {
		[self.notesCloudCheckbox setState:NSControlStateValueOff];
	}
}

- (void) loadCategories
{
	NSString* xmlrpc_endpoint = [RFSettings stringForKey:kExternalBlogEndpoint account:self.selectedAccount];
	if (xmlrpc_endpoint) {
		[self.websiteProgressSpinner startAnimation:nil];

		NSString* blog_s = [RFSettings stringForKey:kExternalBlogID account:self.selectedAccount];
		NSString* username = [RFSettings stringForKey:kExternalBlogUsername account:self.selectedAccount];
		NSString* password = [SAMKeychain passwordForService:@"ExternalBlog" account:username];
		
		if (!blog_s || !username || !password) {
			return;
		}
		
		NSNumber* blog_id = [NSNumber numberWithInteger:[blog_s integerValue]];
		NSString* taxonomy = @"category";
		
		NSArray* params = @[ blog_id, username, password, taxonomy ];
		
		RFXMLRPCRequest* request = [[RFXMLRPCRequest alloc] initWithURL:xmlrpc_endpoint];
		[request sendMethod:@"wp.getTerms" params:params completion:^(UUHttpResponse* response) {
			RFXMLRPCParser* xmlrpc = [RFXMLRPCParser parsedResponseFromData:response.rawResponse];

			NSMutableArray* new_categories = [NSMutableArray array];
			NSMutableArray* new_ids = [NSMutableArray array];
			for (NSDictionary* cat_info in xmlrpc.responseParams.firstObject) {
				[new_categories addObject:cat_info[@"name"]];
				[new_ids addObject:cat_info[@"term_id"]];
			}

			RFDispatchMainAsync (^{
				[self.categoryPopup removeAllItems];
				
				for (NSInteger i = 0; i < new_ids.count; i++) {
					NSString* cat_title = new_categories[i];
					NSNumber* cat_id = new_ids[i];
					NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:cat_title action:NULL keyEquivalent:@""];
					item.tag = cat_id.integerValue;
					[self.categoryPopup.menu addItem:item];
				}
				
				self.hasLoadedCategories = YES;
				[self updateMenus];
				[self.websiteProgressSpinner stopAnimation:nil];
			});
		}];
	}
}

- (void) selectFirstAccount
{
	NSSet* first_item = [NSSet setWithObject:[NSIndexPath indexPathForItem:0 inSection:0]];
	[self.accountsCollectionView selectItemsAtIndexPaths:first_item scrollPosition:NSCollectionViewScrollPositionNone];
	RFAccount* a = [self.accounts firstObject];
	[self showSettingsForAccount:a];
}

- (void) refreshAccounts
{
	[self setupAccounts];
	[self.accountsCollectionView reloadData];
	[self selectFirstAccount];

	RFDispatchSeconds (0.5, ^{
		// delay slightly to give message pane time to potentially finish
		[self showMenusIfWordPress];
	});
}

- (void) showSettingsForAccount:(RFAccount *)account
{
	self.selectedAccount = account;
	
	[self setupWebsiteField];
    [self setupDayOneField];
	[self setupRobotsGlobalSettings];
	[self updateRadioButtons];
	[self updateMenus];

	RFDispatchSeconds (0.5, ^{
		// delay slightly to give message pane time to potentially finish
		[self showMenusIfWordPress];
	});
}

- (void) promptNewAccount
{
	NSString* url = @"https://micro.blog/account/mac";
	[[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:url]];
}

#pragma mark -

- (IBAction) setHostedBlog:(id)sender
{
	[RFSettings setBool:NO forKey:kExternalBlogIsPreferred account:self.selectedAccount];
	[self updateRadioButtons];
	[self showMenusIfWordPress];
}

- (IBAction) setWordPressBlog:(id)sender
{
	[RFSettings setBool:YES forKey:kExternalBlogIsPreferred account:self.selectedAccount];
	[self updateRadioButtons];
	[self showMenusIfWordPress];
}

- (IBAction) websiteReturnButtonPressed:(id)sender
{
	[self hideWebsiteReturnButton];
	[self checkWebsite];
}

- (IBAction) postFormatChanged:(NSPopUpButton *)sender
{
	NSString* s = [[sender selectedItem] title];
	[RFSettings setString:s forKey:kExternalBlogFormat account:self.selectedAccount];
}

- (IBAction) categoryChanged:(NSPopUpButton *)sender
{
	NSInteger tag = [[sender selectedItem] tag];
	NSString* s = [NSString stringWithFormat:@"%ld", (long)tag];
	[RFSettings setString:s forKey:kExternalBlogCategory account:self.selectedAccount];
}

- (void) controlTextDidChange:(NSNotification *)notification
{
    if ([notification.object isEqual:self.websiteField]) {
        NSString* s = self.websiteField.stringValue;
        if (s.length > 0) {
            [self showWebsiteReturnButton];
        }
        else {
            [self hideWebsiteReturnButton];
        }
    }
    else if ([notification.object isEqual:self.dayOneJournalNameField]) {
        [self dayOneTextDidChange];
    }
}

- (IBAction) websiteTextChanged:(NSTextField *)sender
{
	[self hideWebsiteReturnButton];
	if (sender.stringValue.length > 0) {
		[self checkWebsite];
	}
}

- (IBAction) textSizeChanged:(NSPopUpButton *)sender
{
	NSInteger tag = [[sender selectedItem] tag];
	[[NSUserDefaults standardUserDefaults] setInteger:tag forKey:kTextSizePrefKey];

	NSString* username = [RFSettings stringForKey:kAccountUsername];
	NSString* token = [SAMKeychain passwordForService:@"Micro.blog" account:username];

	NSString* url = [NSString stringWithFormat:@"https://micro.blog/hybrid/signin?token=%@&fontsize=%ld&plainjs=1", token, (long)tag];
	[UUHttpSession get:url queryArguments:nil completionHandler:^(UUHttpResponse* response) {
		RFDispatchMainAsync (^{
			[[NSNotificationCenter defaultCenter] postNotificationName:kRefreshTimelineNotification object:self];
		});
	}];
}

- (IBAction) showGeneralPane:(id)sender
{
	self.notesPane.hidden = YES;
	self.backupPane.hidden = YES;
	self.robotsPane.hidden = YES;
	[self.window.contentView addSubview:self.generalPane];
	[self.generalPane setFrameOrigin:NSMakePoint(0, 0)];
	self.generalPane.hidden = NO;
}

- (IBAction) showNotesPane:(id)sender
{
	self.generalPane.hidden = YES;
	self.backupPane.hidden = YES;
	self.robotsPane.hidden = YES;
	[self.window.contentView addSubview:self.notesPane];
	[self.notesPane setFrameOrigin:NSMakePoint(0, 0)];
	self.notesPane.hidden = NO;
}

- (IBAction) showBackupPane:(id)sender
{
	self.generalPane.hidden = YES;
	self.notesPane.hidden = YES;
	self.robotsPane.hidden = YES;
	[self.window.contentView addSubview:self.backupPane];
	[self.backupPane setFrameOrigin:NSMakePoint(0, 0)];
	self.backupPane.hidden = NO;
	[self updateBackupRecentsEnabled];
	[self updateBackupDateField];
	[self updateBackupProgressBarWithProgress:nil status:nil];
}

- (IBAction) showRobotsPane:(id)sender
{
	self.generalPane.hidden = YES;
	self.notesPane.hidden = YES;
	self.backupPane.hidden = YES;
	[self.window.contentView addSubview:self.robotsPane];
	[self.robotsPane setFrameOrigin:NSMakePoint(0, 0)];
	self.robotsPane.hidden = NO;
	[self updateRobotsSettingsIfAllowed];
	[self refreshAccountSettingsFromServer];
}

- (IBAction) folderCheckboxChanged:(id)sender
{
	[[NSUserDefaults standardUserDefaults] setBool:([sender state] == NSControlStateValueOn) forKey:kSaveNotesToFolderPrefKey];
	[[NSNotificationCenter defaultCenter] postNotificationName:kNotesFolderPreferenceChangedNotification object:self];
}

- (IBAction) cloudCheckboxChanged:(id)sender
{
	[[NSUserDefaults standardUserDefaults] setBool:([sender state] == NSControlStateValueOn) forKey:kSaveKeyToCloudPrefKey];
}

- (IBAction) showNotesFolder:(id)sender
{
	NSString* notes_folder = [RFAccount notesFolder];
	NSURL* url = [NSURL fileURLWithPath:notes_folder];
	[[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[ url ]];
}

- (IBAction) showBackupsFolder:(id)sender
{
	NSString* notes_folder = [RFAccount backupsFolder];
	NSURL* url = [NSURL fileURLWithPath:notes_folder];
	[[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[ url ]];
}

- (IBAction) backupsFolderCheckboxChanged:(id)sender
{
	[[NSUserDefaults standardUserDefaults] setBool:([sender state] == NSControlStateValueOn) forKey:kSaveBackupsToFolderPrefKey];
	[self updateBackupRecentsEnabled];
	[self updateBackupDateField];
}

- (IBAction) backupsRecentsChanged:(id)sender
{
	NSInteger backups_to_keep = [[sender selectedItem] tag];
	[[NSUserDefaults standardUserDefaults] setInteger:backups_to_keep forKey:kBackupsToKeepPrefKey];
}

- (IBAction) cancelBackup:(id)sender
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kCancelBackupNotification object:self];
}

- (IBAction) aiCheckboxChecked:(id)sender
{
	if (!self.robotsCheckbox.enabled || ![RFSettings boolForKey:kIsUsingAI]) {
		[self setupRobotsGlobalSettings];
		return;
	}

	if (self.robotsCheckbox.state == NSControlStateValueOn) {
		[self enableLocalRobotsModel];
	}
	else {
		[self disableLocalRobotsModel];
	}
}

- (IBAction) aiGlobalCheckboxChecked:(id)sender
{
	RFAccount* account = [RFSettings defaultAccount];
	NSString* username = account.username;
	if (!username.length || self.pendingAISettings[username]) {
		[self setupRobotsGlobalSettings];
		return;
	}

	BOOL is_using_ai = (self.robotsGlobalCheckbox.state == NSControlStateValueOn);
	self.aiSettingsRequestID++;
	self.pendingAISettings[username] = @(is_using_ai);
	[self setupRobotsGlobalSettings];

	RFClient* client = [[RFClient alloc] initWithPath:@"/account/ai"];
	NSDictionary* args = @{
		@"is_using_ai": @(is_using_ai ? 1 : 0)
	};
	[client postWithParams:args completion:^(UUHttpResponse* response) {
		NSInteger status = response.httpResponse.statusCode;
		NSDictionary* result = [response.parsedResponse isKindOfClass:[NSDictionary class]] ? response.parsedResponse : nil;
		id error = result[@"error"];
		BOOL success = !response.httpError && status >= 200 && status < 300 && result && (!error || error == [NSNull null]);

		dispatch_async(dispatch_get_main_queue(), ^{
			[self.pendingAISettings removeObjectForKey:username];
			BOOL is_current = [username isEqualToString:[RFSettings defaultAccount].username];
			if (success) {
				[RFSettings setBool:is_using_ai forKey:kIsUsingAI account:account];
				if (is_current) {
					[[NSNotificationCenter defaultCenter] postNotificationName:kRefreshAccountsNotification object:self];
				}
				return;
			}

			if (is_current) {
				[self setupRobotsGlobalSettings];
				[self refreshAccountSettingsFromServer];
			}
			NSString* message = [error isKindOfClass:[NSString class]] ? error : nil;
			if (message.length == 0 && response.httpError && (status < 200 || status >= 300)) {
				message = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
			}
			NSString* title = [NSString stringWithFormat:@"Couldn’t Save AI Setting for @%@", username];
			[NSAlert rf_showOneButtonAlert:title message:message button:@"OK" completionHandler:NULL];
		});
	}];
}

- (void) updateRobotsSettings
{
	self.isRobotsMachineSupported = [MBRobotsController isSupportedMachine];
	self.robotsStatusField.stringValue = [MBRobotsController hasSupportedHardware] ? @"Requires: 20 GB available storage" : @"Requires: M1 or later and 24 GB of memory";
	[self updateLocalAICheckboxEnabled];

	if (!self.isRobotsMachineSupported) {
		self.robotsCheckbox.state = NSControlStateValueOff;
		[[NSUserDefaults standardUserDefaults] setBool:NO forKey:kUseLocalAIModelsPrefKey];
		[self hideRobotsDownloadProgress];
	}
}

- (void) updateRobotsSettingsIfAllowed
{
	if ([self shouldSkipRobotsSettingsUpdate]) {
		[self updateRobotsStatusForEnabledModel];
		return;
	}

	[self updateRobotsSettings];
}

- (BOOL) shouldSkipRobotsSettingsUpdate
{
	if (self.robotsController.isDownloading) {
		return YES;
	}

	if (self.robotsCheckbox.state == NSControlStateValueOn) {
		return YES;
	}

	return [[NSUserDefaults standardUserDefaults] boolForKey:kUseLocalAIModelsPrefKey];
}

- (void) updateRobotsStatusForEnabledModel
{
	if (self.robotsCheckbox.state != NSControlStateValueOn || ![MBRobotsModel isLocalModelAvailable]) {
		return;
	}

	double storage_gb = (double)[MBRobotsModel localModelStorageBytes] / kBytesPerGB;
	self.robotsStatusField.stringValue = [NSString stringWithFormat:@"Using storage: %.1f GB", storage_gb];
}

- (void) enableLocalRobotsModel
{
	[self updateRobotsSettings];

	if (!self.isRobotsMachineSupported) {
		return;
	}

	if ([MBRobotsModel isLocalModelAvailable]) {
		[self robotsDownloadDidFinishWithSuccess:YES cancelled:NO error:nil];
		return;
	}

	__weak RFPreferencesController* weak_self = self;
	[self.robotsController startDownloadingModelWithProgress:^(BOOL indeterminate, double progress, NSString* detail) {
		[weak_self updateRobotsDownloadProgressIndeterminate:indeterminate progress:progress detail:detail];
	} completion:^(BOOL success, BOOL cancelled, NSError* error) {
		[weak_self robotsDownloadDidFinishWithSuccess:success cancelled:cancelled error:error];
	}];
}

- (void) disableLocalRobotsModel
{
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:kUseLocalAIModelsPrefKey];

	if (self.robotsController.isDownloading) {
		[self.robotsController cancelDownload];
	}

	[MBRobotsModel unloadModel];
	[MBRobotsModel deleteLocalModelFiles];
	[self hideRobotsDownloadProgress];
	[self updateRobotsSettings];
}

- (void) updateRobotsDownloadProgressIndeterminate:(BOOL)indeterminate progress:(double)progress detail:(NSString *)detail
{
	if (self.robotsCheckbox.state != NSControlStateValueOn) {
		return;
	}

	self.downloadModelProgressBar.hidden = NO;
	self.downloadModelStatusField.hidden = NO;
	self.downloadModelRemainingField.hidden = (detail.length == 0);
	self.downloadModelRemainingField.stringValue = detail ?: @"";

	self.downloadModelProgressBar.minValue = 0.0;
	self.downloadModelProgressBar.maxValue = 1.0;
	self.downloadModelProgressBar.indeterminate = indeterminate;
	if (indeterminate) {
		[self.downloadModelProgressBar startAnimation:nil];
	}
	else {
		[self.downloadModelProgressBar stopAnimation:nil];
		self.downloadModelProgressBar.doubleValue = MAX(0.0, MIN(1.0, progress));
	}
}

- (void) robotsDownloadDidFinishWithSuccess:(BOOL)success cancelled:(BOOL)cancelled error:(NSError *)error
{
	// Cancellation already cleared the UI. Ignore callbacks queued before it.
	if (cancelled || self.robotsCheckbox.state != NSControlStateValueOn) {
		return;
	}

	[self hideRobotsDownloadProgress];
	[[NSUserDefaults standardUserDefaults] setBool:success forKey:kUseLocalAIModelsPrefKey];
	if (success) {
		[self updateRobotsStatusForEnabledModel];
		[MBRobotsModel preloadModelWithCompletion:^(BOOL preload_success) {
			if (!preload_success && [MBRobotsModel isLocalModelEnabled]) {
				[NSAlert rf_showOneButtonAlert:@"Couldn’t Load Local AI Model" message:@"The model files are on your Mac. Micro.blog will try loading them again the next time you use local AI." button:@"OK" completionHandler:NULL];
			}
		}];
	}
	else {
		self.robotsCheckbox.state = NSControlStateValueOff;
		[self updateRobotsSettings];
		NSString* message = error.localizedDescription ?: @"The download didn’t finish. Check your internet connection and available storage, then try again.";
		[NSAlert rf_showOneButtonAlert:@"Couldn’t Download Local AI Model" message:message button:@"OK" completionHandler:NULL];
	}
}

- (void) hideRobotsDownloadProgress
{
	self.downloadModelProgressBar.hidden = YES;
	self.downloadModelProgressBar.indeterminate = NO;
	self.downloadModelProgressBar.doubleValue = 0.0;
	[self.downloadModelProgressBar stopAnimation:nil];
	self.downloadModelStatusField.hidden = YES;
	self.downloadModelRemainingField.hidden = YES;
	self.downloadModelRemainingField.stringValue = @"";
}

- (void) backupDidUpdateNotification:(NSNotification *)notification
{
	NSNumber* progress = [notification.userInfo objectForKey:kCurrentBackupProgressKey];
	NSString* status = [notification.userInfo objectForKey:kCurrentBackupStatusKey];
	[self updateBackupDateField];
	[self updateBackupProgressBarWithProgress:progress status:status];
}

- (IBAction) showSecretKey:(id)sender
{
	if (self.notesKeyField.hidden) {
		NSString* s = [SAMKeychain passwordForService:@"Micro.blog Notes" account:@""];
		if (s) {
			self.notesKeyField.stringValue = s;
			self.notesKeyField.hidden = NO;

			[self generateQRCode:s];
			self.qrCodeView.hidden = NO;
			self.qrCodeArrow.hidden = NO;
			self.qrCodeInfo.hidden = NO;
			
			[self.showNotesKeyButton setTitle:@"Hide Secret Key"];
		}
	}
	else {
		self.notesKeyField.stringValue = @"";
		self.notesKeyField.hidden = YES;
		self.qrCodeView.hidden = YES;
		self.qrCodeArrow.hidden = YES;
		self.qrCodeInfo.hidden = YES;

		[self.showNotesKeyButton setTitle:@"Show Secret Key"];
	}
}

- (void) generateQRCode:(NSString *)key
{
	NSString* s = [NSString stringWithFormat:@"strata://qrcode/%@", key];
	NSData* d = [s dataUsingEncoding:NSUTF8StringEncoding];

	// QR code generator filter
	CIFilter* filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
	[filter setValue:d forKey:@"inputMessage"];
	[filter setValue:@"H" forKey:@"inputCorrectionLevel"];

	// figure out how to scale this up, 2x for retina
	CIImage* cg_img = filter.outputImage;
	CGFloat scale = (self.qrCodeView.bounds.size.width / cg_img.extent.size.width) * 2.0;
	CGAffineTransform t = CGAffineTransformMakeScale(scale, scale);

	// transform and convert to an NSImage
	CIImage* ci_img = [cg_img imageByApplyingTransform:t];
	NSImage* img = [[NSImage alloc] initWithSize:self.qrCodeView.bounds.size];
	[img addRepresentation:[NSCIImageRep imageRepWithCIImage:ci_img]];

	[self.qrCodeView setImage:img];
}

- (IBAction) saveSecretKey:(id)sender
{
	NSString* s = [SAMKeychain passwordForService:@"Micro.blog Notes" account:@""];
	if (s) {
		NSSavePanel* panel = [NSSavePanel savePanel];
		panel.nameFieldStringValue = @"microblog_notes_key.txt";
		NSModalResponse response = [panel runModal];
		if (response == NSModalResponseOK) {
			[s writeToURL:panel.URL atomically:NO encoding:NSUTF8StringEncoding error:NULL];
		}
	}
}

#pragma mark -

- (void) showMessage:(NSString *)message
{
	self.messageField.stringValue = message;
	
	if (self.messageTopConstraint.constant < -1) {
		[NSAnimationContext runAnimationGroup:^(NSAnimationContext * _Nonnull context) {
			NSRect win_r = self.window.frame;
			win_r.size.height += self.messageHeader.bounds.size.height;
			win_r.origin.y -= self.messageHeader.bounds.size.height;

			context.duration = [self.window animationResizeTime:win_r];
			
			self.messageTopConstraint.animator.constant = -1;
			[self.window.animator setFrame:win_r display:YES];
		} completionHandler:^{
		}];
	}
}

- (void) hideMessage
{
	self.messageTopConstraint.constant = -(self.messageHeader.bounds.size.height);
	
	NSSize win_size = self.window.frame.size;
	win_size.height -= (self.messageHeader.bounds.size.height + kToolbarHeight);
	[self.window setContentSize:win_size];
}

- (void) showMenusIfWordPress
{
	if ([RFSettings boolForKey:kExternalBlogIsPreferred account:self.selectedAccount] && [[RFSettings stringForKey:kExternalBlogApp account:self.selectedAccount] isEqualToString:@"WordPress"]) {
		if (!self.isShowingWordPressMenus) {
			[self setWordPressEnabled:YES];
            self.isShowingWordPressMenus = YES;
		}
	}
	else {
		if (self.isShowingWordPressMenus) {
			[self setWordPressEnabled:NO];
            self.isShowingWordPressMenus = NO;
		}
	}
}

- (void) setWordPressEnabled:(BOOL)isEnabled
{
	self.postFormatField.enabled = isEnabled;
	self.postFormatPopup.enabled = isEnabled;
	self.categoryField.enabled = isEnabled;
	self.categoryPopup.enabled = isEnabled;
}

- (void) hideWordPressMenus
{
	[self setWordPressEnabled:NO];
	self.isShowingWordPressMenus = NO;
}

- (void) updateRadioButtons
{
	if (![RFSettings boolForKey:kExternalBlogIsPreferred account:self.selectedAccount]) {
		self.publishHostedBlog.state = NSControlStateValueOn;
		self.publishWordPressBlog.state = NSControlStateValueOff;
		self.websiteField.enabled = NO;
		self.postFormatPopup.enabled = NO;
		self.categoryPopup.enabled = NO;
	}
	else {
		self.publishHostedBlog.state = NSControlStateValueOff;
		self.publishWordPressBlog.state = NSControlStateValueOn;
		self.websiteField.enabled = YES;
		self.postFormatPopup.enabled = YES;
		self.categoryPopup.enabled = YES;
	}
}

-  (void) updateMenus
{
	NSString* selected_format = [RFSettings stringForKey:kExternalBlogFormat account:self.selectedAccount];
	NSString* selected_category = [RFSettings stringForKey:kExternalBlogCategory account:self.selectedAccount];
    NSString* selected_dayOneJournal = [RFSettings stringForKey:kDayOneJournalName account:self.selectedAccount];

	if (self.hasLoadedCategories) {
		if ([RFSettings boolForKey:kExternalBlogIsPreferred account:self.selectedAccount]) {
			self.postFormatPopup.enabled = YES;
			self.categoryPopup.enabled = YES;
		}
	}

	if (selected_format) {
		[self.postFormatPopup selectItemWithTitle:selected_format];
	}
	
	if (selected_category) {
		[self.categoryPopup selectItemWithTag:selected_category.integerValue];
	}

    if (selected_dayOneJournal) {
        [self.dayOneJournalNameField setStringValue:selected_dayOneJournal];
    }
}

- (void) showWebsiteReturnButton
{
	self.websiteReturnButton.animator.alphaValue = 1.0;
}

- (void) hideWebsiteReturnButton
{
	self.websiteReturnButton.animator.alphaValue = 0.0;
}

- (void) checkWebsite
{
	[self.websiteProgressSpinner startAnimation:nil];

	NSString* full_url = [self normalizeURL:self.websiteField.stringValue];
	[RFSettings setString:full_url forKey:kExternalBlogURL account:self.selectedAccount];

	UUHttpRequest* request = [UUHttpRequest getRequest:full_url queryArguments:nil];
	[UUHttpSession executeRequest:request completionHandler:^(UUHttpResponse* response) {
		RFXMLLinkParser* rsd_parser = [RFXMLLinkParser parsedResponseFromData:response.rawResponse withRelValue:@"EditURI"];
		if ([rsd_parser.foundURLs count] > 0) {
			NSString* rsd_url = [rsd_parser.foundURLs firstObject];
            RFDispatchMainAsync (^{
				[self.websiteProgressSpinner stopAnimation:nil];

                self.wordpressController = [[RFWordpressController alloc] initWithWebsite:full_url rsdURL:rsd_url];
				[self.window beginSheet:self.wordpressController.window completionHandler:^(NSModalResponse returnCode) {
					if (returnCode == NSModalResponseOK) {
						[self showMessage:@"Weblog settings have been updated."];
					}
                    self.wordpressController = nil;
				}];
            });
		}
		else {
			RFXMLLinkParser* micropub_parser = [RFXMLLinkParser parsedResponseFromData:response.rawResponse withRelValue:@"micropub"];
			if ([micropub_parser.foundURLs count] > 0) {
				RFXMLLinkParser* auth_parser = [RFXMLLinkParser parsedResponseFromData:response.rawResponse withRelValue:@"authorization_endpoint"];
				RFXMLLinkParser* token_parser = [RFXMLLinkParser parsedResponseFromData:response.rawResponse withRelValue:@"token_endpoint"];
				if (([auth_parser.foundURLs count] > 0) && ([token_parser.foundURLs count] > 0)) {
					NSString* auth_endpoint = [auth_parser.foundURLs firstObject];
					NSString* token_endpoint = [token_parser.foundURLs firstObject];
					NSString* micropub_endpoint = [micropub_parser.foundURLs firstObject];
					
					NSString* micropub_state = [[[NSString uuGenerateUUIDString] lowercaseString] stringByReplacingOccurrencesOfString:@"-" withString:@""];

					NSMutableString* auth_with_params = [auth_endpoint mutableCopy];
					if (![auth_with_params containsString:@"?"]) {
						[auth_with_params appendString:@"?"];
					}
					[auth_with_params appendFormat:@"me=%@", [full_url rf_urlEncoded]];
					[auth_with_params appendFormat:@"&redirect_uri=%@", [@"https://micro.blog/micropub/redirect" rf_urlEncoded]];
					[auth_with_params appendFormat:@"&client_id=%@", [@"https://micro.blog/" rf_urlEncoded]];
					[auth_with_params appendFormat:@"&state=%@", micropub_state];
					[auth_with_params appendString:@"&scope=create"];
					[auth_with_params appendString:@"&response_type=code"];

					[RFSettings setString:micropub_state forKey:kExternalMicropubState account:self.selectedAccount];
					[RFSettings setString:token_endpoint forKey:kExternalMicropubTokenEndpoint account:self.selectedAccount];
					[RFSettings setString:micropub_endpoint forKey:kExternalMicropubPostingEndpoint account:self.selectedAccount];

					RFDispatchMainAsync (^{
						[self.websiteProgressSpinner stopAnimation:nil];
						[[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:auth_with_params]];
					});
				}
			}
			else {
				RFDispatchMainAsync (^{
					[self.websiteProgressSpinner stopAnimation:nil];
					[NSAlert rf_showOneButtonAlert:@"Error Discovering Settings" message:@"Could not find the XML-RPC endpoint or Micropub API for your weblog." button:@"OK" completionHandler:NULL];
				});
			}
		}
	}];
}

- (NSString *) normalizeURL:(NSString *)url
{
	NSString* s = url;
	if (![s containsString:@"http"]) {
		s = [@"http://" stringByAppendingString:s];
	}
	
	return s;
}

#pragma mark -

- (NSInteger) collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section
{
	return self.accounts.count;
}

- (NSCollectionViewItem *) collectionView:(NSCollectionView *)collectionView itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath
{
	RFAccount* a = [self.accounts objectAtIndex:indexPath.item];
	
	RFAccountCell* item = (RFAccountCell *)[collectionView makeItemWithIdentifier:kAccountCellIdentifier forIndexPath:indexPath];
	[item setupWithAccount:a];

//	NSLog (@"setting up account: %@, self: %@", a.username, [self description]);

	return item;
}

//- (void) collectionView:(NSCollectionView *)collectionView willDisplayItem:(RFAccountCell *)item forRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath
//{
//	RFAccount* a = [self.accounts objectAtIndex:indexPath.item];
//	[item setupWithAccount:a loadProfile:YES];
//}

- (void) collectionView:(NSCollectionView *)collectionView didSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)indexPaths
{
	NSIndexPath* index_path = [indexPaths anyObject];
	if ((index_path.item + 1) == self.accounts.count) {
		[self promptNewAccount];
	}
	else {
		RFAccount* a = [self.accounts objectAtIndex:index_path.item];
		[self showSettingsForAccount:a];
	}
}

#pragma mark -

- (void) setupDayOneField
{
    [self hideDayOneReturnButton];
    self.dayOneJournalNameField.delegate = self;

    NSString* s = [RFSettings stringForKey:kDayOneJournalName account:self.selectedAccount];

    if (s) {
        self.dayOneJournalNameField.stringValue = s;
    }
    else {
        self.dayOneJournalNameField.stringValue = @"";
    }
}

- (void) dayOneTextDidChange
{
    NSString* s = self.dayOneJournalNameField.stringValue;

    if (s.length > 0) {
        [self showDayOneReturnButton];
    }
    else {
        [self hideDayOneReturnButton];
    }
}

- (IBAction) dayOneTextChanged:(NSTextField *)sender
{
    [self saveDayOneJournal];
}

- (IBAction) dayOneJournalReturnClicked:(NSButton *)sender
{
    [self saveDayOneJournal];
}

- (void) showDayOneReturnButton
{
    self.dayOneReturnButton.hidden = NO;
}

- (void) hideDayOneReturnButton
{
    self.dayOneReturnButton.hidden = YES;
}

- (void) saveDayOneJournal
{
	NSString* new_journal_name = self.dayOneJournalNameField.stringValue;
	NSString* old_journal_name = [RFSettings stringForKey:kDayOneJournalName account:self.selectedAccount];
	BOOL has_changed = ![new_journal_name isEqualToString:old_journal_name];
	
	// save the new value regardless of whether it changed
	[RFSettings setString:new_journal_name forKey:kDayOneJournalName account:self.selectedAccount];
	
	// determine the message based on the new value
	NSString* alertMessage = @"Day One will import to the default journal (first in list).";
	if (new_journal_name.length > 0) {
		alertMessage = [NSString stringWithFormat:@"Day One will import to \"%@\". Make sure it exists.", new_journal_name];
	}
	
	if (has_changed) {
		// only show the message if the value actually changed
		[self hideDayOneReturnButton];
		RFDispatchMainAsync (^{
			[self showMessage:alertMessage];
		});
	} else {
		// hide message if the value didn't change
		[self hideDayOneReturnButton];
	}
}

@end
