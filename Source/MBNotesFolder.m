//
//  MBNotesFolder.m
//  Micro.blog
//

#import "MBNotesFolder.h"

#import "MBNote.h"
#import "MBNotesDatabase.h"
#import "RFAccount.h"
#import "RFConstants.h"
#import <CoreServices/CoreServices.h>
#import <sys/stat.h>

@implementation MBNotesFolder
{
	FSEventStreamRef _stream;
	void (^_changeHandler)(NSNumber*);
}

static void NotesFolderChanged(ConstFSEventStreamRef stream, void* context, size_t count, void* paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId eventIDs[])
{
	void (^handler)(NSArray*) = (__bridge id)context;
	handler((__bridge NSArray*)paths);
}

- (instancetype) initWithChangeHandler:(void (^)(NSNumber* noteID))handler
{
	self = [super init];
	if (self) {
		_changeHandler = [handler copy];
		NSString* folder = [[RFAccount notesFolder] stringByResolvingSymlinksInPath];

		// Watch the directory so atomic replacements and in-place writes both work.
		void (^changes)(NSArray*) = ^(NSArray* paths) {
			NSMutableSet* changed_ids = [NSMutableSet set];
			for (NSString* path in paths) {
				if (![path.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath isEqualToString:folder]) {
					continue;
				}
				NSString* filename = path.lastPathComponent;
				long long note_id = filename.longLongValue;
				if (note_id > 0 && [filename isEqualToString:[NSString stringWithFormat:@"%lld.md", note_id]]) {
					[changed_ids addObject:@(note_id)];
				}
			}
			dispatch_async(dispatch_get_main_queue(), ^{
				for (NSNumber* note_id in changed_ids) {
					handler(note_id);
				}
			});
		};

		FSEventStreamContext context = { 0, (__bridge void*)changes, CFRetain, CFRelease, NULL };
		FSEventStreamCreateFlags flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf;
		_stream = FSEventStreamCreate(NULL, NotesFolderChanged, &context, (__bridge CFArrayRef)@[folder], kFSEventStreamEventIdSinceNow, 0.3, flags);
		if (_stream) {
			FSEventStreamSetDispatchQueue(_stream, [MBNotesFolder fileQueue]);
			if (!FSEventStreamStart(_stream)) {
				FSEventStreamInvalidate(_stream);
				FSEventStreamRelease(_stream);
				_stream = NULL;
			}
		}
		if (!_stream) {
			NSLog(@"Could not watch the Notes folder. Checking for edits on refresh only.");
		}
	}
	return self;
}

- (void) dealloc
{
	if (_stream) {
		FSEventStreamStop(_stream);
		FSEventStreamInvalidate(_stream);
		FSEventStreamRelease(_stream);
	}
}

+ (NSString *) pathForNoteID:(NSNumber *)noteID
{
	if (![[NSUserDefaults standardUserDefaults] boolForKey:kSaveNotesToFolderPrefKey] || ![noteID isKindOfClass:[NSNumber class]] || noteID.longLongValue <= 0) {
		return nil;
	}

	NSString* filename = [NSString stringWithFormat:@"%lld.md", noteID.longLongValue];
	NSString* path = [[RFAccount notesFolder] stringByAppendingPathComponent:filename];
	struct stat info;
	if (lstat(path.fileSystemRepresentation, &info) == 0 && (!S_ISREG(info.st_mode) || info.st_nlink != 1)) {
		return nil;
	}
	return path;
}

+ (NSString *) textForNoteID:(NSNumber *)noteID
{
	NSString* path = [self pathForNoteID:noteID];
	return path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
}

// Keep bulk exports off the UI thread and preserve the order of saves and deletes.
+ (dispatch_queue_t) fileQueue
{
	static dispatch_queue_t queue;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		queue = dispatch_queue_create("blog.micro.notes.files", DISPATCH_QUEUE_SERIAL);
	});
	return queue;
}

- (void) reconcileNotes:(NSArray *)notes
{
	NSMutableDictionary* snapshots = [NSMutableDictionary dictionary];
	for (MBNote* note in notes) {
		if (note.noteID && note.text) {
			snapshots[note.noteID] = note.text;
		}
	}
	[MBNotesFolder writeSnapshots:snapshots changeHandler:_changeHandler];
}

+ (void) saveText:(NSString *)text forNoteID:(NSNumber *)noteID
{
	if (noteID && text) {
		[self writeSnapshots:@{ noteID: [text copy] } changeHandler:nil];
	}
}

+ (void) writeSnapshots:(NSDictionary *)snapshots changeHandler:(void (^)(NSNumber*))handler
{
	if (!snapshots.count || ![[NSUserDefaults standardUserDefaults] boolForKey:kSaveNotesToFolderPrefKey]) {
		return;
	}
	dispatch_async([self fileQueue], ^{
		MBNotesDatabase* db = [[MBNotesDatabase alloc] init];
		for (NSNumber* note_id in snapshots) {
			NSString* path = [self pathForNoteID:note_id];
			if (!path) {
				continue;
			}
			NSString* text = snapshots[note_id];
			NSData* digest = [MBNotesDatabase digestForText:text];
			NSData* previous = [db markdownDigestForNoteID:note_id];
			NSError* error = nil;
			NSString* file_text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&error];
			if (!file_text && error.code != NSFileReadNoSuchFileError) {
				continue;
			}
			// A file edit or save can reach SQLite while a page waits in the queue.
			if (handler && ![digest isEqual:previous] && ![text isEqualToString:[db noteWithID:note_id].text]) {
				continue;
			}
			if (![text isEqualToString:file_text]) {
				// An edit can precede its FSEvent or happen while the app is closed.
				if (file_text && previous && ![previous isEqual:[MBNotesDatabase digestForText:file_text]]) {
					if (handler) {
						dispatch_async(dispatch_get_main_queue(), ^{ handler(note_id); });
						continue;
					}
					// Both sides changed. Keep the external text alongside the saved note.
					NSString* backup = [NSString stringWithFormat:@"%@ (conflict %@).md", path.stringByDeletingPathExtension, NSUUID.UUID.UUIDString];
					if (![[NSFileManager defaultManager] copyItemAtPath:path toPath:backup error:&error]) {
						NSLog(@"Could not preserve conflicting Markdown for note %@: %@", note_id, error.localizedDescription);
						continue;
					}
				}
				if (![text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
					NSLog(@"Could not save Markdown for note %@: %@", note_id, error.localizedDescription);
					continue;
				}
			}
			if (![digest isEqual:previous] && ![db saveMarkdownDigest:digest forNoteID:note_id]) {
				NSLog(@"Could not record the Markdown change for note %@.", note_id);
			}
		}
		[db close];
	});
}

+ (void) removeFileForNoteID:(NSNumber *)noteID
{
	dispatch_async([self fileQueue], ^{
		NSString* path = [self pathForNoteID:noteID];
		if (path && unlink(path.fileSystemRepresentation) != 0 && errno != ENOENT) {
			NSLog(@"Could not remove Markdown for note %@: %s", noteID, strerror(errno));
		}
		MBNotesDatabase* db = [[MBNotesDatabase alloc] init];
		[db removeMarkdownDigestForNoteID:noteID];
		[db close];
	});
}

@end
