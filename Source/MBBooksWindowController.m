//
//  MBBooksWindowController.m
//  Micro.blog
//
//  Created by Manton Reece on 5/19/22.
//  Copyright © 2022 Micro.blog. All rights reserved.
//

#import "MBBooksWindowController.h"

#import "RFBookshelf.h"
#import "MBBook.h"
#import "MBNote.h"
#import "MBNotebook.h"
#import "MBBookCell.h"
#import "MBBookNoteController.h"
#import "MBBookSearchDetailsController.h"
#import "MBSeparatorView.h"
#import "RFClient.h"
#import "RFMacros.h"
#import "RFConstants.h"
#import "NSString+Extras.h"
#import "NSColor+Extras.h"
#import "NSError+Extras.h"

static NSString* const kShowBookDetailsPrefKey = @"ShowBookDetails";

@interface MBBooksWindowController ()

@property (assign, nonatomic) BOOL loadingReadingNotebook;
@property (assign, nonatomic) NSUInteger bookshelfRequestID;
@property (assign, nonatomic) NSUInteger searchRequestID;
@property (assign, nonatomic) BOOL showsBookshelfDetails;
@property (assign, nonatomic) NSUInteger detailsLayoutRequestID;
@property (strong, nonatomic) MBBookSearchDetailsController* bookDetailsController;
@property (strong, nonatomic) NSView* detailsDivider;
@property (strong, nonatomic) IBOutlet NSLayoutConstraint* bookshelfWidthConstraint;
@property (strong, nonatomic) NSLayoutConstraint* detailsWidthConstraint;
@property (strong, nonatomic) NSLayoutConstraint* detailsTrailingConstraint;

@end

@implementation MBBooksWindowController

- (instancetype) initWithBookshelf:(RFBookshelf *)bookshelf
{
	self = [super initWithWindowNibName:@"BooksWindow"];
	if (self) {
		self.bookshelf = bookshelf;
		self.allBooks = @[];
		self.currentBooks = @[];
		self.coversQueue = [NSMutableSet set];
	}
	
	return self;
}

- (void) windowDidLoad
{
	[super windowDidLoad];
	
	[self setupTitle];
	[self setupTable];
	[self setupBookDetails];
	[self setupNotifications];
	[self setupBooksCount];
	[self setupBrowser];
	
	[self fetchBooks];
	[self fetchBookshelves];
}

- (void) showWindow:(id)sender
{
	if (!self.window.isVisible) {
		self.showsBookshelfDetails = [[NSUserDefaults standardUserDefaults] boolForKey:kShowBookDetailsPrefKey];
		[self selectFirstShelfBookIfNeeded];
		[self updateBookDetailsLayoutAnimated:NO];
	}
	[super showWindow:sender];
}

- (void) setupTitle
{
	self.window.title = self.bookshelf.title;
}

- (void) setupTable
{
	[self.tableView registerNib:[[NSNib alloc] initWithNibNamed:@"BookCell" bundle:nil] forIdentifier:@"BookCell"];
	[self.tableView setTarget:self];
	[self.tableView setDoubleAction:@selector(openRow:)];
	self.contextMenu.delegate = self;
	self.window.initialFirstResponder = self.tableView;
}

- (void) setupNotifications
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(addBookNotification:) name:kAddBookNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(addNoteNotification:) name:kAddNoteNotification object:nil];
}

- (void) setupBookDetails
{
	NSView* container = self.window.contentView;
	NSScrollView* books_scroll_view = self.tableView.enclosingScrollView;

	self.bookDetailsController = [[MBBookSearchDetailsController alloc] init];
	self.bookDetailsController.book = nil;
	NSView* details_view = self.bookDetailsController.view;
	details_view.translatesAutoresizingMaskIntoConstraints = NO;
	details_view.hidden = YES;
	[container addSubview:details_view];
	self.detailsDivider = [[MBSeparatorView alloc] initWithFrame:NSZeroRect];
	self.detailsDivider.translatesAutoresizingMaskIntoConstraints = NO;
	self.detailsDivider.hidden = YES;
	[container addSubview:self.detailsDivider];

	// Split only the content below the full-width header.
	self.detailsWidthConstraint = [books_scroll_view.trailingAnchor constraintEqualToAnchor:self.detailsDivider.leadingAnchor];
	self.detailsTrailingConstraint = [details_view.trailingAnchor constraintEqualToAnchor:container.trailingAnchor];
	[NSLayoutConstraint activateConstraints:@[
		self.detailsTrailingConstraint,
		[details_view.topAnchor constraintEqualToAnchor:books_scroll_view.topAnchor],
		[details_view.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
		[details_view.widthAnchor constraintEqualToAnchor:container.widthAnchor multiplier:0.35],
		[self.detailsDivider.trailingAnchor constraintEqualToAnchor:details_view.leadingAnchor],
		[self.detailsDivider.topAnchor constraintEqualToAnchor:books_scroll_view.topAnchor],
		[self.detailsDivider.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
		[self.detailsDivider.widthAnchor constraintEqualToConstant:1]
	]];
}

- (void) updateBookDetailsLayoutAnimated:(BOOL)animated
{
	BOOL visible = [self isSearch] || self.showsBookshelfDetails;
	NSView* details_view = self.bookDetailsController.view;
	if (visible) {
		[self updateBookDetails];
	}
	else if (details_view.hidden) {
		return;
	}

	NSUInteger request_id = ++self.detailsLayoutRequestID;
	BOOL slide = animated && ![NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion;
	NSView* container = self.window.contentView;
	[container layoutSubtreeIfNeeded];
	CGFloat hidden_offset = NSWidth(details_view.frame) + NSWidth(self.detailsDivider.frame);
	if (visible && details_view.hidden) {
		self.detailsTrailingConstraint.constant = slide ? hidden_offset : 0;
		[self setBookDetailsViewsVisible:YES];
		[container layoutSubtreeIfNeeded];
	}

	[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
		context.duration = slide ? 0.25 : 0;
		self.detailsTrailingConstraint.animator.constant = visible ? 0 : hidden_offset;
	} completionHandler:^{
		if (slide && !visible && request_id == self.detailsLayoutRequestID) {
			[self setBookDetailsViewsVisible:NO];
		}
	}];
	if (!slide && !visible) {
		[self setBookDetailsViewsVisible:NO];
	}
}

- (void) setBookDetailsViewsVisible:(BOOL)visible
{
	[NSLayoutConstraint deactivateConstraints:@[self.bookshelfWidthConstraint, self.detailsWidthConstraint]];
	(visible ? self.detailsWidthConstraint : self.bookshelfWidthConstraint).active = YES;
	self.bookDetailsController.view.hidden = !visible;
	self.detailsDivider.hidden = !visible;
	if (!visible) {
		self.bookDetailsController.book = nil;
	}
}

- (MBBook *) selectedBook
{
	NSInteger row = self.tableView.selectedRow;
	return (row >= 0 && row < self.currentBooks.count) ? self.currentBooks[row] : nil;
}

- (void) selectFirstShelfBookIfNeeded
{
	if (self.showsBookshelfDetails && ![self isSearch] && self.tableView.selectedRow < 0 && self.currentBooks.count > 0) {
		[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
	}
}

- (void) setBookshelfDetailsVisible:(BOOL)visible
{
	self.showsBookshelfDetails = visible;
	[[NSUserDefaults standardUserDefaults] setBool:visible forKey:kShowBookDetailsPrefKey];
	[self updateBookDetailsLayoutAnimated:YES];
}

- (void) updateBookDetails
{
	if ([self isSearch] || self.showsBookshelfDetails) {
		MBBook* book = [self selectedBook];
		if (self.bookDetailsController.book != book) {
			self.bookDetailsController.book = book;
		}
	}
}

- (MBBook *) bookFromFeedItem:(NSDictionary *)item
{
	NSMutableArray* author_names = [NSMutableArray array];
	for (NSDictionary* info in item[@"authors"]) {
		NSString* name = info[@"name"];
		if ([name isKindOfClass:[NSString class]] && name.length > 0) {
			[author_names addObject:name];
		}
	}

	NSDictionary* metadata = [item[@"_microblog"] isKindOfClass:[NSDictionary class]] ? item[@"_microblog"] : nil;
	MBBook* book = [[MBBook alloc] init];
	book.bookID = item[@"id"];
	book.title = item[@"title"];
	book.authors = author_names;
	book.coverURL = item[@"image"];
	book.isbn = metadata[@"isbn"];
	book.backgroundURL = [metadata[@"background_url"] isKindOfClass:[NSString class]] ? metadata[@"background_url"] : nil;
	book.backgroundColor = [metadata[@"background_color"] isKindOfClass:[NSString class]] ? metadata[@"background_color"] : nil;
	book.bookDescription = item[@"content_text"];
	id page_count = metadata[@"page_count"] ?: item[@"page_count"];
	if ([page_count isKindOfClass:[NSNumber class]]) {
		book.pageCount = MAX(0, [page_count integerValue]);
	}
	return book;
}

- (void) setupBooksCount
{
	if ([self isSearch]) {
		self.booksCountField.hidden = YES;
	}
	else {
		NSString* s;
		if (self.allBooks.count == 0) {
			s = @"";
		}
		else if (self.allBooks.count == 1) {
			s = @"1 book";
		}
		else {
			s = [NSString stringWithFormat:@"%lu books", (unsigned long)self.allBooks.count];
		}
		self.booksCountField.stringValue = s;
		self.booksCountField.hidden = NO;
	}
}

- (void) setupBrowser
{
	self.browserMenuItem.title = [NSString mb_openInBrowserString];
}

- (void) setupBookshelvesMenu
{
	for (RFBookshelf* shelf in self.bookshelves) {
		if (![shelf isLibrary]) {
			NSMenuItem* new_item = [self.contextMenu addItemWithTitle:shelf.title action:@selector(assignToBookshelf:) keyEquivalent:@""];
			new_item.representedObject = shelf;
		}
	}
	
	if ([self.bookshelf isLibrary]) {
		NSMenu* menu = [self.deleteMenuItem menu];
		[menu removeItem:self.deleteMenuItem];
		[menu removeItem:self.deleteSeparatorItem];
	}
}

#pragma mark -

- (void) fetchBooks
{
	NSUInteger request_id = ++self.bookshelfRequestID;
	[self.progressSpinner startAnimation:nil];

	NSDictionary* args = @{};
	
	RFClient* client = [[RFClient alloc] initWithPath:[NSString stringWithFormat:@"/books/bookshelves/%@", self.bookshelf.bookshelfID]];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		if (response.httpError || ![response.parsedResponse isKindOfClass:[NSDictionary class]] || ![response.parsedResponse[@"items"] isKindOfClass:[NSArray class]]) {
			RFDispatchMainAsync (^{
				if (request_id == self.bookshelfRequestID && ![self isSearch]) {
					[self.progressSpinner stopAnimation:nil];
				}
			});
			return;
		}

		NSMutableArray* new_books = [NSMutableArray array];

		NSArray* items = [response.parsedResponse objectForKey:@"items"];
		for (NSDictionary* item in items) {
			[new_books addObject:[self bookFromFeedItem:item]];
		}

		RFDispatchMainAsync (^{
			if (request_id != self.bookshelfRequestID) {
				return;
			}
			[self applyBookshelfBooks:new_books];
			if (![self isSearch]) {
				[self.progressSpinner stopAnimation:nil];
			}
		});
	}];
}

- (void) applyBookshelfBooks:(NSArray *)newBooks
{
	BOOL searching = [self isSearch];
	MBBook* selected_book = searching ? nil : [self selectedBook];
	id selected_key = selected_book.bookID ?: selected_book.isbn;
	NSMutableDictionary* previous_books = [NSMutableDictionary dictionary];
	for (MBBook* book in self.allBooks) {
		id key = book.bookID ?: book.isbn;
		if (key) {
			previous_books[key] = book;
		}
	}

	NSMutableArray* refreshed_books = [NSMutableArray arrayWithCapacity:newBooks.count];
	NSUInteger selected_row = NSNotFound;
	for (MBBook* book in newBooks) {
		MBBook* refreshed_book = book;
		id key = book.bookID ?: book.isbn;
		MBBook* previous_book = key ? previous_books[key] : nil;
		if (previous_book && [previous_book hasSameDetailsAsBook:book]) {
			refreshed_book = previous_book;
		}
		else if (previous_book) {
			[self.coversQueue removeObject:previous_book];
			if (previous_book.coverURL == book.coverURL || [previous_book.coverURL isEqual:book.coverURL]) {
				book.coverImage = previous_book.coverImage;
			}
			else if ([previous_book.isbn isEqual:book.isbn]) {
				// The disk cache uses the ISBN, so a changed URL needs a new cover.
				NSString* path = [book pathForCachedCover];
				if (path) {
					[[NSFileManager defaultManager] removeItemAtPath:path error:nil];
				}
			}
		}
		if ([selected_key isEqual:key]) {
			selected_row = refreshed_books.count;
		}
		[refreshed_books addObject:refreshed_book];
	}

	if ([self.allBooks isEqualToArray:refreshed_books]) {
		return;
	}
	self.allBooks = refreshed_books;
	if (!searching) {
		self.currentBooks = refreshed_books;
		[self.tableView reloadData];
		if (selected_row != NSNotFound) {
			[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:selected_row] byExtendingSelection:NO];
		}
		else if (selected_book) {
			[self.tableView deselectAll:nil];
		}
		[self selectFirstShelfBookIfNeeded];
		[self setupBooksCount];
		[self updateBookDetails];
	}
}

- (void) fetchBooksForSearch:(NSString *)search
{
	NSUInteger request_id = ++self.searchRequestID;
	self.booksCountField.hidden = YES;
	[self.progressSpinner startAnimation:nil];
	
	NSDictionary* args = @{
		@"q": search,
		@"format": @"jsonfeed"
	};
	
	RFClient* client = [[RFClient alloc] initWithPath:@"/books/search"];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		if (![response.parsedResponse isKindOfClass:[NSDictionary class]] || ![response.parsedResponse[@"items"] isKindOfClass:[NSArray class]]) {
			RFDispatchMainAsync (^{
				if (request_id == self.searchRequestID) {
					[self.progressSpinner stopAnimation:nil];
				}
			});
			return;
		}

		NSMutableArray* new_books = [NSMutableArray array];

		NSArray* items = [response.parsedResponse objectForKey:@"items"];
		for (NSDictionary* item in items) {
			[new_books addObject:[self bookFromFeedItem:item]];
		}

		RFDispatchMainAsync (^{
			if (request_id != self.searchRequestID) {
				return;
			}
			self.currentBooks = new_books;
			[self.progressSpinner stopAnimation:nil];
			[self.tableView reloadData];
			if (new_books.count > 0) {
				[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
				[self.tableView scrollRowToVisible:0];
			}
			[self updateBookDetails];
		});
	}];
}

- (void) fetchBookshelves
{
	self.bookshelves = @[];

	NSDictionary* args = @{};
	
	RFClient* client = [[RFClient alloc] initWithPath:@"/books/bookshelves"];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		if ([response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			NSMutableArray* new_bookshelves = [NSMutableArray array];

			NSArray* items = [response.parsedResponse objectForKey:@"items"];
			for (NSDictionary* item in items) {
				RFBookshelf* shelf = [[RFBookshelf alloc] init];
				shelf.bookshelfID = [item objectForKey:@"id"];
				shelf.title = [item objectForKey:@"title"];
				shelf.booksCount = [[item objectForKey:@"_microblog"] objectForKey:@"books_count"];
				shelf.type = [[item objectForKey:@"_microblog"] objectForKey:@"type"];

				[new_bookshelves addObject:shelf];
			}

			RFDispatchMainAsync (^{
				self.bookshelves = new_bookshelves;
				[self setupBookshelvesMenu];
			});
		}
	}];
}

- (void) addBook:(MBBook *)book toBookshelf:(RFBookshelf *)bookshelf
{
	[self.progressSpinner startAnimation:nil];

	NSDictionary* params = @{
		@"title": book.title,
		@"author": [book.authors firstObject],
		@"isbn": book.isbn,
		@"cover_url": book.coverURL,
		@"bookshelf_id": bookshelf.bookshelfID
	};
	
	RFClient* client = [[RFClient alloc] initWithPath:@"/books"];
	[client postWithParams:params completion:^(UUHttpResponse* response) {
		NSInteger status = response.httpResponse.statusCode;
		if (response.httpError || status < 200 || status >= 300 || ![response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			RFDispatchMainAsync (^{
				[self.progressSpinner stopAnimation:nil];
			});
			return;
		}

		RFDispatchMainAsync (^{
			[self.progressSpinner stopAnimation:nil];
			self.allBooks = @[];
			[self.searchField setStringValue:@""];
			[self search:self.searchField];
			[self fetchBooks];

			[[NSNotificationCenter defaultCenter] postNotificationName:kBookWasAddedNotification object:self userInfo:@{ kBookWasAddedBookshelfKey: bookshelf }];
		});
	}];
}

- (void) removeBook:(MBBook *)book fromBookshelf:(RFBookshelf *)bookshelf
{
	[self.progressSpinner startAnimation:nil];

	RFClient* client = [[RFClient alloc] initWithFormat:@"/books/bookshelves/%@/remove/%@", bookshelf.bookshelfID, book.bookID];
	[client deleteWithObject:nil completion:^(UUHttpResponse* response) {
		if (![response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			RFDispatchMainAsync (^{
				[self.progressSpinner stopAnimation:nil];
			});
			return;
		}

		RFDispatchMainAsync (^{
			[self.progressSpinner stopAnimation:nil];
			[self fetchBooks];

			[[NSNotificationCenter defaultCenter] postNotificationName:kBookWasRemovedNotification object:self userInfo:@{ kBookWasRemovedBookshelfKey: bookshelf }];
		});
	}];
}

- (void) assignBook:(MBBook *)book toBookshelf:(RFBookshelf *)bookshelf
{
	[self.progressSpinner startAnimation:nil];

	NSDictionary* params = @{
		@"book_id": book.bookID
	};
	
	RFClient* client = [[RFClient alloc] initWithFormat:@"/books/bookshelves/%@/assign", bookshelf.bookshelfID];
	[client postWithParams:params completion:^(UUHttpResponse* response) {
		if (![response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			RFDispatchMainAsync (^{
				[self.progressSpinner stopAnimation:nil];
			});
			return;
		}

		RFDispatchMainAsync (^{
			[self.progressSpinner stopAnimation:nil];
			[self fetchBooks];

			[[NSNotificationCenter defaultCenter] postNotificationName:kBookWasAssignedNotification object:self userInfo:@{ kBookWasAssignedBookshelfKey: bookshelf }];
		});
	}];
}

- (BOOL) isSearch
{
	return [[self.searchField stringValue] length] > 0;
}

- (void) downloadCoverForBook:(MBBook *)book
{
	[self.coversQueue addObject:book];
	if (self.coversTimer == nil) {
		// timer to check for book covers to download, max 4 at a time
		self.coversTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer * _Nonnull timer) {
			if (self.coverDownloadsCount < 4) {
				[self checkCovers];
			}
		}];
	}
}

- (void) checkCovers
{
	MBBook* b = [self.coversQueue anyObject];
	if (b) {
		self.coverDownloadsCount++;
		[self.coversQueue removeObject:b];
		
		NSImage* cached_img = [b cachedCover];
		if (cached_img) {
			b.coverImage = cached_img;
			[self updateCoverForBook:b];
			self.coverDownloadsCount--;
		}
		else {
			NSString* url = [NSString stringWithFormat:@"https://micro.blog/photos/300x/%@", [b.coverURL rf_urlEncoded]];
			
			[UUHttpSession get:url queryArguments:nil completionHandler:^(UUHttpResponse* response) {
				RFDispatchMain(^{
					BOOL still_in_use = [self.allBooks containsObject:b] || [self.currentBooks containsObject:b];
					if (still_in_use && [response.parsedResponse isKindOfClass:[NSImage class]]) {
						NSImage* img = response.parsedResponse;
						b.coverImage = img;
						[b setCachedCover:img];
						[self updateCoverForBook:b];
					}
					self.coverDownloadsCount--;
				});
			}];
		}
	}
}

- (void) updateCoverForBook:(MBBook *)book
{
	[self.tableView enumerateAvailableRowViewsUsingBlock:^(NSTableRowView* rowView, NSInteger row) {
		MBBookCell* cell = (MBBookCell *)rowView;
		if (cell.book == book) {
			cell.coverImageView.image = book.coverImage;
		}
	}];
	if (self.bookDetailsController.book == book) {
		[self.bookDetailsController updateCover];
	}
}

#pragma mark -

- (IBAction) search:(id)sender
{
	// Invalidate pending searches even when clearing or shortening the query.
	self.searchRequestID++;
	NSString* s = [sender stringValue];
	[self.tableView deselectAll:nil];
	if (s.length == 0) {
		self.currentBooks = self.allBooks;
	}
	else {
		self.currentBooks = @[];
	}
	[self.tableView reloadData];
	[self selectFirstShelfBookIfNeeded];
	[self setupBooksCount];
	[self updateBookDetailsLayoutAnimated:NO];
	if (s.length >= 3) {
		[self fetchBooksForSearch:s];
	}
	else {
		[self.progressSpinner stopAnimation:nil];
	}
}

- (void) addBookNotification:(NSNotification *)notification
{
	MBBook* b = [[notification userInfo] objectForKey:kAddBookKey];
	RFBookshelf* shelf = [[notification userInfo] objectForKey:kAddBookBookshelfKey];
	if ([shelf.bookshelfID isEqualToNumber:self.bookshelf.bookshelfID]) {
		[self addBook:b toBookshelf:self.bookshelf];
	}
}

- (void) addNoteNotification:(NSNotification *)notification
{
	MBBookCell* cell = notification.object;
	if (![cell isKindOfClass:[MBBookCell class]] || cell.window != self.window) {
		// Only the window containing the clicked row should open the sheet.
		return;
	}
	if (![MBNote hasSecretKey] || self.loadingReadingNotebook || self.noteController || self.window.attachedSheet) {
		return;
	}

	MBBook* book = notification.userInfo[kAddNoteBookKey];
	self.loadingReadingNotebook = YES;
	[self.progressSpinner startAnimation:nil];

	// get the reading notebook
	RFClient* client = [[RFClient alloc] initWithPath:@"/notes/notebooks"];
	[client getWithQueryArguments:@{} completion:^(UUHttpResponse* response) {
		RFDispatchMain(^{
			self.loadingReadingNotebook = NO;
			[self.progressSpinner stopAnimation:nil];
			if (!self.window.isVisible) {
				return;
			}

			NSDictionary* result = [response.parsedResponse isKindOfClass:[NSDictionary class]] ? response.parsedResponse : nil;
			NSArray* items = [result[@"items"] isKindOfClass:[NSArray class]] ? result[@"items"] : nil;
			if (response.httpError || response.httpResponse.statusCode != 200 || !items) {
				NSString* message = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
				[self showAddNoteError:message ?: @"Could not load your notebooks. Please try again."];
				return;
			}

			for (NSDictionary* item in items) {
				if (![item isKindOfClass:[NSDictionary class]] || ![item[@"id"] isKindOfClass:[NSNumber class]]) {
					continue;
				}
				NSDictionary* mb = [item[@"_microblog"] isKindOfClass:[NSDictionary class]] ? item[@"_microblog"] : nil;
				if ([mb[@"type"] isEqual:@"reading"] || [item[@"title"] isEqual:@"Reading"]) {
					NSDictionary* colors = [mb[@"colors"] isKindOfClass:[NSDictionary class]] ? mb[@"colors"] : nil;
					MBNotebook* notebook = [[MBNotebook alloc] init];
					notebook.notebookID = item[@"id"];
					notebook.name = [item[@"title"] isKindOfClass:[NSString class]] ? item[@"title"] : @"Reading";
					notebook.lightColor = [colors[@"light"] isKindOfClass:[NSString class]] ? [NSColor mb_colorFromString:colors[@"light"]] : [NSColor textBackgroundColor];
					notebook.darkColor = [colors[@"dark"] isKindOfClass:[NSString class]] ? [NSColor mb_colorFromString:colors[@"dark"]] : [NSColor textBackgroundColor];

					self.noteController = [[MBBookNoteController alloc] initWithBook:book readingNotebook:notebook];
					[self.window beginSheet:self.noteController.window completionHandler:^(NSModalResponse returnCode) {
						self.noteController = nil;
					}];
					return;
				}
			}
			[self showAddNoteError:@"Your Reading notebook could not be found. Open Notes to finish setting up your notebooks, then try again."];
		});
	}];
}

- (void) showAddNoteError:(NSString *)message
{
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = @"Error Adding Note";
	alert.informativeText = message;
	[alert addButtonWithTitle:@"OK"];
	[alert beginSheetModalForWindow:self.window completionHandler:nil];
}

- (IBAction) addNote:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if ([MBNote hasSecretKey] && row >= 0 && row < self.currentBooks.count) {
		MBBookCell* cell = (MBBookCell *)[self.tableView rowViewAtRow:row makeIfNecessary:YES];
		[cell addNote:sender];
	}
}

- (IBAction) delete:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if (row >= 0) {
		MBBook* b = [self.currentBooks objectAtIndex:row];
		
		NSAlert* sheet = [[NSAlert alloc] init];
		sheet.messageText = [NSString stringWithFormat:@"Remove \"%@\"?", b.title];
		sheet.informativeText = [NSString stringWithFormat:@"This book will be removed from the bookshelf \"%@\".", self.bookshelf.title];
		[sheet addButtonWithTitle:@"Remove"];
		[sheet addButtonWithTitle:@"Cancel"];
		[sheet beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse returnCode) {
			if (returnCode == 1000) {
				[self removeBook:b fromBookshelf:self.bookshelf];
			}
		}];
	}
}

- (IBAction) startNewPost:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if (row >= 0) {
		MBBook* b = [self.currentBooks objectAtIndex:row];
		
		NSString* link = [b microblogURL];
		NSString* s;
		if (b.authors.count > 0) {
			s = [NSString stringWithFormat:@"%@: [%@](%@) by %@ 📚", self.bookshelf.title, b.title, link, [b.authors firstObject]];
		}
		else {
			s = [NSString stringWithFormat:@"%@: [%@](%@) 📚", self.bookshelf.title, b.title, link];
		}
				
		NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"microblog://post?text=%@", [s rf_urlEncoded]]];
		[[NSWorkspace sharedWorkspace] openURL:url];
	}
}

- (IBAction) openRow:(id)sender
{
	BOOL double_clicked = (sender == self.tableView);
	if ([self isSearch]) {
		[self openInBrowser:sender];
	}
	else if ([self selectedBook] && (!double_clicked || self.tableView.clickedRow >= 0)) {
		[self setBookshelfDetailsVisible:double_clicked ? !self.showsBookshelfDetails : YES];
	}
}

- (void) cancelOperation:(id)sender
{
	if (![self isSearch] && self.showsBookshelfDetails) {
		[self setBookshelfDetailsVisible:NO];
	}
	else {
		[self.nextResponder tryToPerform:_cmd with:sender];
	}
}

- (IBAction) openInBrowser:(id)sender
{
	MBBook* b = [self selectedBook];
	if (b) {
		NSURL* url = [NSURL URLWithString:[b microblogURL]];
		[[NSWorkspace sharedWorkspace] openURL:url];
	}
}

- (IBAction) copyLink:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if (row >= 0) {
		MBBook* b = [self.currentBooks objectAtIndex:row];
		NSPasteboard* pb = [NSPasteboard generalPasteboard];
		[pb clearContents];
		[pb setString:[b microblogURL] forType:NSPasteboardTypeString];
	}
}

- (IBAction) copyMarkdown:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if (row >= 0) {
		MBBook* b = [self.currentBooks objectAtIndex:row];
		NSPasteboard* pb = [NSPasteboard generalPasteboard];
		[pb clearContents];
		NSString* s = [NSString stringWithFormat:@"[%@](%@)", b.title, [b microblogURL]];
		[pb setString:s forType:NSPasteboardTypeString];
	}
}

- (IBAction) assignToBookshelf:(NSMenuItem *)sender
{
	RFBookshelf* shelf = sender.representedObject;
	if (shelf) {
		NSInteger row = self.tableView.selectedRow;
		if (row >= 0) {
			MBBook* b = [self.currentBooks objectAtIndex:row];
			[self assignBook:b toBookshelf:shelf];
		}
	}
}

- (void) menuNeedsUpdate:(NSMenu *)menu
{
	for (NSMenuItem* item in menu.itemArray) {
		if (item.action == @selector(addNote:)) {
			item.hidden = [self isSearch] || ![MBNote hasSecretKey];
		}
	}
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(addNote:)) {
		NSInteger row = self.tableView.selectedRow;
		return ![self isSearch] && [MBNote hasSecretKey] && row >= 0 && row < self.currentBooks.count;
	}
	else if (item.action == @selector(assignToBookshelf:)) {
		RFBookshelf* shelf = item.representedObject;
		if ([shelf.bookshelfID isEqualToNumber:self.bookshelf.bookshelfID]) {
			[item setState:NSControlStateValueOn];
		}
		else {
			[item setState:NSControlStateValueOff];
		}
	}
	else if (item.action == @selector(performFindPanelAction:)) {
		return YES;
	}
	else if (item.action == @selector(newDocument:)) {
		NSInteger row = self.tableView.selectedRow;
		if (row >= 0) {
			[item setTitle:@"New Post with Book"];
		}
		else {
			[item setTitle:@"New Post"];
		}
	}

	return ![self isSearch];
}

- (void) performFindPanelAction:(id)sender
{
	[self.searchField becomeFirstResponder];
}

- (void) newDocument:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if (row >= 0) {
		[self startNewPost:nil];
	}
	else {
		// try to bubble it up to the top to be handled
		[[NSApplication sharedApplication] tryToPerform:@selector(newDocument:) with:sender];
	}
}

#pragma mark -

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return self.currentBooks.count;
}

- (NSView *) tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row
{
	// The custom row contains the controls; a column view would cover them.
	return nil;
}

- (NSTableRowView *) tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row
{
	MBBookCell* cell = [tableView makeViewWithIdentifier:@"BookCell" owner:self];

	if (row < self.currentBooks.count) {
		MBBook* b = [self.currentBooks objectAtIndex:row];
		[cell setupWithBook:b inBookshelf:self.bookshelf searchResult:[self isSearch]];
	}

	return cell;
}

- (void) tableView:(NSTableView *)tableView didAddRowView:(NSTableRowView *)rowView forRow:(NSInteger)row
{
	MBBook* b = [self.currentBooks objectAtIndex:row];
	
	if ((b.coverImage == nil) && (b.coverURL.length > 0)) {
		[self downloadCoverForBook:b];
	}
}

- (void) tableViewSelectionDidChange:(NSNotification *)notification
{
	[self updateBookDetails];
}

@end
