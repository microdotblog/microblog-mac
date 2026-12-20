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

#if DEBUG
static const BOOL kUseSamplePostStatus = YES;
#endif

@interface MBLogsController ()
@property (strong, nonatomic) IBOutlet MBPostStatusView* statusView;
@property (strong, nonatomic) NSDate* nextStatusCheck;
@property (assign, nonatomic) BOOL isFetchingStatus;
@property (assign, nonatomic) NSUInteger accountGeneration;
@end

@implementation MBLogsController

- (id) init
{
	self = [super initWithWindowNibName:@"Logs" owner:self];
	if (self) {
		self.allLogs = @[];
		self.errorLogs = @[];
	}
	
	return self;
}

- (void) windowDidLoad
{
	[super windowDidLoad];
	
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
			[self fetchStatusIfNeeded];
		}
	}];
}

- (void) setupNotifications
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(windowWillClose:) name:NSWindowWillCloseNotification object:self.window];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshStatus:) name:NSWindowDidChangeOcclusionStateNotification object:self.window];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshStatus:) name:kCheckTimelineNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accountDidChange:) name:kSwitchAccountNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accountDidChange:) name:kSignOutNotification object:nil];
}

- (void) refresh
{
	[self setupTimer];
	[self fetchLogs];
	// The first refresh runs before AppKit reports the panel as visible.
	self.nextStatusCheck = nil;
	[self fetchStatusIfNeeded];
}

- (void) accountDidChange:(NSNotification *)notification
{
	self.accountGeneration++;
	self.isFetchingStatus = NO;
	self.statusView.status = nil;
	self.allLogs = @[];
	self.errorLogs = @[];
	self.latestDate = nil;
	[self.tableView reloadData];
	[self.progressSpinner stopAnimation:nil];
	if ([notification.name isEqual:kSignOutNotification]) {
		[self close];
	}
	else {
		RFDispatchMainAsync(^{
			[self refreshStatus:nil];
		});
	}
}

- (void) refreshStatus:(NSNotification *)notification
{
	self.nextStatusCheck = nil;
	if (self.window.occlusionState & NSWindowOcclusionStateVisible) {
		[self fetchStatusIfNeeded];
	}
}

- (void) fetchStatusIfNeeded
{
	if (self.isFetchingStatus || self.nextStatusCheck.timeIntervalSinceNow > 0) {
		return;
	}

#if DEBUG
	if (kUseSamplePostStatus) {
		NSDictionary* sample = [self samplePostStatus];
		NSAssert([MBPostStatusView isValidStatus:sample], @"Invalid post status sample");
		self.statusView.status = sample;
		self.nextStatusCheck = [NSDate distantFuture];
		return;
	}
#endif

	if (![RFSettings stringForKey:kAccountUsername].length) {
		return;
	}
	NSUInteger generation = self.accountGeneration;
	self.isFetchingStatus = YES;
	self.nextStatusCheck = [NSDate dateWithTimeIntervalSinceNow:30];
	RFClient* client = [[RFClient alloc] initWithPath:@"/posts/status/latest"];
	[client getWithCompletion:^(UUHttpResponse* response) {
		NSInteger code = response.httpResponse.statusCode;
		NSDictionary* status = code == 200 && !response.httpError ? [response parsedResponse] : nil;
		RFDispatchMainAsync(^{
			if (generation != self.accountGeneration) {
				return;
			}
			self.isFetchingStatus = NO;
			if (code == 401 || code == 403 || ([status isKindOfClass:[NSDictionary class]] && status.count == 0)) {
				self.statusView.status = nil;
			}
			else if ([MBPostStatusView isValidStatus:status]) {
				self.statusView.status = status;
				if ([status[@"polling"] boolValue]) {
					self.nextStatusCheck = nil;
				}
			}
		});
	}];
}

#if DEBUG
- (NSDictionary *) samplePostStatus
{
	return @{
		@"title": @"Last week’s hack is like I got punched in the…",
		@"hostname": @"manton.micro.blog",
		@"posted_at": @"2026-12-20T18:22:56Z",
		@"status_url": @"",
		@"posted": @4,
		@"total": @4,
		@"polling": @NO,
		@"delivery_states": @[ @"done", @"done", @"done", @"done" ],
		@"nodes": @[
			@{ @"service": @"blog", @"name": @"Your blog", @"state": @"done", @"label": @"Published", @"color": @"#e78308" },
			@{ @"service": @"feed", @"name": @"Blog feed", @"state": @"done", @"label": @"Post found", @"color": @"#da6a20" },
			@{ @"service": @"timeline", @"name": @"Micro.blog timeline", @"state": @"done", @"label": @"Posted", @"color": @"#e78308" },
			@{ @"service": @"bluesky", @"name": @"Bluesky", @"state": @"done", @"label": @"Posted", @"color": @"#087dec" },
			@{ @"service": @"threads", @"name": @"Threads", @"state": @"done", @"label": @"Posted", @"color": @"#586172" },
			@{ @"service": @"fediverse", @"name": @"Fediverse", @"state": @"done", @"label": @"Posted", @"color": @"#9500ff" }
		]
	};
}
#endif

- (void) fetchLogs
{
	if (![RFSettings stringForKey:kAccountUsername].length) {
		return;
	}
	NSUInteger generation = self.accountGeneration;
	[self.progressSpinner startAnimation:nil];
	
	RFClient* client = [[RFClient alloc] initWithPath:@"/users/logs"];
	[client getWithQueryArguments:@{} completion:^(UUHttpResponse* response) {
		if ([[response parsedResponse] isKindOfClass:[NSArray class]]) {
			NSMutableArray* new_logs = [NSMutableArray array];
			NSMutableArray* new_errors = [NSMutableArray array];
			for (NSDictionary* info in [response parsedResponse]) {
				MBLog* log = [[MBLog alloc] init];
				NSString* date_s = [info objectForKey:@"date"];
				log.date = [NSDate uuDateFromRfc3339String:date_s];
				log.message = [info objectForKey:@"message"];
				[new_logs addObject:log];
				if ([[info objectForKey:@"is_error"] boolValue]) {
					[new_errors addObject:log];
				}
			}
			
			RFDispatchMain(^{
				if (generation != self.accountGeneration) {
					return;
				}
				self.allLogs = new_logs;
				self.errorLogs = new_errors;

				if ([self checkNeedingReload]) {
					[self reloadRestoringSelection];
				}

				[self fetchErrors];
			});
		}
	}];
}

- (void) fetchErrors
{
	NSUInteger generation = self.accountGeneration;
	RFClient* client = [[RFClient alloc] initWithPath:@"/users/logs/errors"];
	[client getWithQueryArguments:@{} completion:^(UUHttpResponse* response) {
		if ([[response parsedResponse] isKindOfClass:[NSArray class]]) {
			NSMutableArray* new_errors = [NSMutableArray array];
			for (NSDictionary* info in [response parsedResponse]) {
				MBLog* log = [[MBLog alloc] init];
				NSString* date_s = [info objectForKey:@"date"];
				log.date = [NSDate uuDateFromRfc3339String:date_s];
				log.message = [info objectForKey:@"message"];
				[new_errors addObject:log];
			}
				
			RFDispatchMain(^{
				if (generation != self.accountGeneration) {
					return;
				}
				self.errorLogs = new_errors;
				
				if ([self checkNeedingReload]) {
					[self reloadRestoringSelection];
				}
				
				[self.progressSpinner stopAnimation:nil];
			});
		}
	}];
}

- (BOOL) checkNeedingReload
{
	MBLog* new_latest = [self.allLogs firstObject];

	if (self.latestDate != nil) {
		if (new_latest && [new_latest.date isEqualTo:self.latestDate]) {
			return NO;
		}
	}
	
	if (new_latest) {
		self.latestDate = new_latest.date;
	}
	
	return YES;
}

- (void) reloadRestoringSelection
{
	NSIndexSet* index_set = [self.tableView selectedRowIndexes];
	[self.tableView reloadData];
	[self.tableView selectRowIndexes:index_set byExtendingSelection:NO];
}

- (IBAction) segmentChanged:(NSSegmentedControl *)sender
{
	self.isShowingErrors = (sender.selectedSegment == 1);
	[self.tableView reloadData];
}

- (void) windowWillClose:(NSNotification *)notification
{
	[self.refreshTimer invalidate];
}

#pragma mark -

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	if (self.isShowingErrors) {
		return self.errorLogs.count;
	}
	else {
		return self.allLogs.count;
	}
}

- (NSTableRowView *) tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row
{
	MBLogCell* cell = [tableView makeViewWithIdentifier:@"LogCell" owner:self];

	if (self.isShowingErrors) {
		if (row < self.errorLogs.count) {
			MBLog* log = [self.errorLogs objectAtIndex:row];
			[cell setupWithLog:log];
		}
	}
	else {
		if (row < self.allLogs.count) {
			MBLog* log = [self.allLogs objectAtIndex:row];
			[cell setupWithLog:log];
		}
	}

	return cell;
}

@end
