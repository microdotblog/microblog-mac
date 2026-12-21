//
//  MBLogsController.m
//  Micro.blog
//
//  Created by Manton Reece on 4/3/24.
//  Copyright © 2024 Micro.blog. All rights reserved.
//

#import "MBLogsController.h"

#import "MBLog.h"
#import "MBLogCell.h"
#import "MBPostStatusView.h"
#import "RFClient.h"
#import "RFSettings.h"
#import "RFMacros.h"
#import "RFConstants.h"
#import "UUDate.h"

@interface MBLogsController () <NSMenuItemValidation>
@property (strong, nonatomic) IBOutlet MBPostStatusView* statusView;
@property (strong, nonatomic) IBOutlet NSLayoutConstraint* statusTopConstraint;
@property (strong, nonatomic) IBOutlet NSButton* clearErrorsButton;
@property (strong, nonatomic) NSArray* logs; // MBLog
@property (strong, nonatomic) NSArray* cachedLogs;
@property (strong, nonatomic) NSArray* cachedErrors;
@property (assign, nonatomic) NSUInteger logsRequestID;
@property (assign, nonatomic) BOOL isFetchingLogs;
@property (assign, nonatomic) BOOL isClearingErrors;
@end

@implementation MBLogsController

- (id) init
{
	self = [super initWithWindowNibName:@"Logs" owner:self];
	if (self) {
		self.logs = @[];
	}
	
	return self;
}

- (void) windowDidLoad
{
	[super windowDidLoad];

	self.window.contentView.clipsToBounds = YES;
	[self setupTable];
	[self setupNotifications];
	[self refresh];
}

- (void) setupTable
{
	[self.tableView registerNib:[[NSNib alloc] initWithNibNamed:@"LogCell" bundle:nil] forIdentifier:@"LogCell"];
}

- (void) setupTimer
{
	[self.refreshTimer invalidate];
	self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:YES block:^(NSTimer* timer) {
		if (self.window.occlusionState & NSWindowOcclusionStateVisible) {
			[self fetchLogs];
		}
	}];
}

- (void) setupNotifications
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(windowWillClose:) name:NSWindowWillCloseNotification object:self.window];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(postStatusDidUpdate:) name:kPostStatusDidUpdateNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accountDidChange:) name:kSwitchAccountNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accountDidChange:) name:kSignOutNotification object:nil];
}

- (void) refresh
{
	[self setupTimer];
	[self fetchLogs];
	// Request the initial status here. The timeline follows check_seconds after that.
	[self requestPostStatus];
}

- (void) accountDidChange:(NSNotification *)notification
{
	[self updatePostStatus:nil];
	self.searchField.stringValue = @"";
	[self invalidateLogRequest];
	[self clearLogs];
	if ([notification.name isEqual:kSignOutNotification]) {
		[self close];
	}
	else {
		RFDispatchMainAsync(^{
			if (self.window.occlusionState & NSWindowOcclusionStateVisible) {
				[self fetchLogs];
				[self requestPostStatus];
			}
		});
	}
}

- (void) requestPostStatus
{
	if ([RFSettings stringForKey:kAccountUsername].length) {
		[[NSNotificationCenter defaultCenter] postNotificationName:kCheckTimelineNotification object:self];
	}
}

- (void) postStatusDidUpdate:(NSNotification *)notification
{
	NSDictionary* status = notification.userInfo;
	if (status.count == 0 || [MBPostStatusView isValidStatus:status]) {
		[self updatePostStatus:status.count ? status : nil];
	}
}

- (void) updatePostStatus:(NSDictionary *)status
{
	BOOL reveal = status && !self.statusView.status && self.window.isVisible && ![NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion;
	self.statusView.status = status;
	if (!status) {
		self.statusTopConstraint.constant = 0;
	}
	else if (reveal) {
		// Start the full-size pane above the window so the cards slide in with the table.
		self.statusTopConstraint.constant = -self.statusView.intrinsicContentSize.height;
		[self.window.contentView layoutSubtreeIfNeeded];

		[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
			context.duration = 0.25;
			self.statusTopConstraint.animator.constant = 0;
		}];
	}
}

- (void) invalidateLogRequest
{
	self.logsRequestID++;
	self.isFetchingLogs = NO;
	self.isClearingErrors = NO;
	self.clearErrorsButton.enabled = YES;
	[self.progressSpinner stopAnimation:nil];
}

- (void) clearLogs
{
	self.cachedLogs = nil;
	self.cachedErrors = nil;
	[self updateLogs:@[]];
}

- (void) fetchLogs
{
	if (self.isFetchingLogs || self.isClearingErrors || ![RFSettings stringForKey:kAccountUsername].length) {
		return;
	}

	NSUInteger request_id = self.logsRequestID;
	self.isFetchingLogs = YES;
	[self.progressSpinner startAnimation:nil];

	BOOL errors_only = self.segmentedControl.selectedSegment == 1;
	NSString* path = errors_only ? @"/users/logs/errors" : @"/users/logs";
	NSString* query = [self.searchField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	NSDictionary* args = query.length ? @{ @"q": query } : @{};
	RFClient* client = [[RFClient alloc] initWithPath:path];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		NSMutableArray* logs = nil;
		NSMutableArray* errors = [NSMutableArray array];
		if (!response.httpError && [response.parsedResponse isKindOfClass:[NSArray class]]) {
			logs = [NSMutableArray array];
			for (NSDictionary* info in response.parsedResponse) {
				if (![info isKindOfClass:[NSDictionary class]] ||
					![info[@"id"] isKindOfClass:[NSNumber class]] ||
					![info[@"date"] isKindOfClass:[NSString class]] ||
					![info[@"message"] isKindOfClass:[NSString class]]) {
					continue;
				}
				MBLog* log = [[MBLog alloc] init];
				log.logID = info[@"id"];
				log.date = [NSDate uuDateFromRfc3339String:info[@"date"]];
				log.message = info[@"message"];
				if (log.date) {
					[logs addObject:log];
					if (!errors_only && [info[@"is_error"] isEqual:@YES]) {
						[errors addObject:log];
					}
				}
			}
		}

		RFDispatchMainAsync(^{
			if (request_id != self.logsRequestID) {
				return;
			}
			self.isFetchingLogs = NO;
			[self.progressSpinner stopAnimation:nil];

			if (logs) {
				if (errors_only) {
					self.cachedErrors = logs;
				}
				else {
					// Show recent errors immediately while the Errors tab loads older ones.
					self.cachedLogs = logs;
					self.cachedErrors = errors;
				}
				[self updateLogs:logs];
			}
		});
	}];
}

- (void) updateLogs:(NSArray *)logs
{
	self.clearErrorsButton.hidden = (self.segmentedControl.selectedSegment != 1 || logs.count == 0);
	if ([self.logs isEqualToArray:logs]) {
		return;
	}

	NSInteger row = self.tableView.selectedRow;
	MBLog* selected = (row >= 0 && row < self.logs.count) ? self.logs[row] : nil;
	self.logs = logs;
	[self.tableView reloadData];

	if (selected) {
		NSUInteger index = [logs indexOfObjectPassingTest:^BOOL(MBLog* log, NSUInteger idx, BOOL* stop) {
			return [log.logID isEqual:selected.logID];
		}];
		if (index == NSNotFound) {
			[self.tableView deselectAll:nil];
		}
		else {
			[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
		}
	}
}

- (IBAction) filterLogs:(id)sender
{
	if (!self.isClearingErrors) {
		[self invalidateLogRequest];
	}

	if (sender == self.searchField) {
		[self clearLogs];
	}
	else {
		NSArray* cached = self.segmentedControl.selectedSegment == 1 ? self.cachedErrors : self.cachedLogs;
		[self updateLogs:cached ?: @[]];
	}
	[self fetchLogs];
}

- (IBAction) clearErrors:(id)sender
{
	if (self.segmentedControl.selectedSegment != 1 || self.logs.count == 0 || self.isClearingErrors || ![RFSettings stringForKey:kAccountUsername].length) {
		return;
	}

	[self invalidateLogRequest];
	NSUInteger request_id = self.logsRequestID;
	self.isClearingErrors = YES;
	self.clearErrorsButton.enabled = NO;
	[self.progressSpinner startAnimation:nil];

	RFClient* client = [[RFClient alloc] initWithPath:@"/account/logs/clear_errors"];
	[client postWithParams:@{} completion:^(UUHttpResponse* response) {
		RFDispatchMainAsync(^{
			if (request_id != self.logsRequestID) {
				return;
			}
			[self invalidateLogRequest];
			if (response.httpError) {
				NSAlert* alert = [[NSAlert alloc] init];
				alert.messageText = @"Couldn’t Clear Errors";
				alert.informativeText = @"Please try again in a moment.";
				[alert beginSheetModalForWindow:self.window completionHandler:nil];
			}
			else {
				self.segmentedControl.selectedSegment = 0;
				[self clearLogs];
			}
			[self fetchLogs];
		});
	}];
}

- (void) performFindPanelAction:(id)sender
{
	[self.searchField selectText:nil];
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(performFindPanelAction:)) {
		return item.tag == NSTextFinderActionShowFindInterface;
	}
	return YES;
}

- (void) windowWillClose:(NSNotification *)notification
{
	[self.refreshTimer invalidate];
	if (self.isClearingErrors) {
		// A pending clear may finish while the window is closed.
		[self clearLogs];
	}
	[self invalidateLogRequest];
}

#pragma mark -

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return self.logs.count;
}

- (NSTableRowView *) tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row
{
	MBLogCell* cell = [tableView makeViewWithIdentifier:@"LogCell" owner:self];
	if (row >= 0 && row < self.logs.count) {
		[cell setupWithLog:self.logs[row]];
	}
	return cell;
}

@end
