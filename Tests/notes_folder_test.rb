# Run with: ruby Tests/notes_folder_test.rb
# Use the app's FMDB checkout, an isolated SQLite database, and a separate editor process.
require 'tmpdir'
root = File.expand_path('..', __dir__)
fmdb = ENV['FMDB_SOURCE'] || Dir[File.expand_path('~/Library/Developer/Xcode/DerivedData/Micro.blog_for_Mac-*/SourcePackages/checkouts/fmdb/src/fmdb')].first
abort 'Build the Mac app first or set FMDB_SOURCE to the FMDB source directory' unless fmdb
db = File.read(File.join(root, 'Source/MBNotesDatabase.m'))
abort 'Missing databasePath' unless db.sub!(/^\+ \(NSString \*\) databasePath\n\{.*?^\}/m, <<~'OBJC')
	+ (NSString *) databasePath
	{
		return [NSProcessInfo.processInfo.arguments[1] stringByAppendingPathComponent:@"test.db"];
	}
OBJC

source = <<~'OBJC'
	#import "MBNotesFolder.h"
	#import "MBNotesDatabase.h"
	#import "MBNote.h"
	#import "RFAccount.h"
	#import "RFConstants.h"

	#pragma clang diagnostic ignored "-Wincomplete-implementation"
	#pragma clang diagnostic ignored "-Wprotocol"
	@implementation RFAccount
	+ (NSString *) notesFolder
	{
		return [NSProcessInfo.processInfo.arguments[1] stringByResolvingSymlinksInPath];
	}
	@end
	@implementation MBNote
	@end
	@interface MBNotesFolder (Testing)
	+ (dispatch_queue_t) fileQueue;
	@end

	static void flushFiles(void)
	{
		dispatch_sync([MBNotesFolder fileQueue], ^{});
	}

	static void waitForChange(BOOL (^done)(void))
	{
		NSDate* limit = [NSDate dateWithTimeIntervalSinceNow:4];
		while (!done() && limit.timeIntervalSinceNow > 0) {
			[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
		}
		NSCAssert(done(), @"Timed out waiting for a Markdown change");
	}

	static void edit(NSString* path, NSString* text, BOOL atomic)
	{
		NSTask* editor = [NSTask new];
		editor.executableURL = NSBundle.mainBundle.executableURL;
		editor.arguments = @[path, text, atomic ? @"atomic" : @"direct"];
		NSCAssert([editor launchAndReturnError:nil], @"Launch editor");
		[editor waitUntilExit];
		NSCAssert(editor.terminationStatus == 0, @"Save from editor");
	}

	int main(int argc, const char* argv[])
	{
		@autoreleasepool {
			if (argc == 4) {
				return [@(argv[2]) writeToFile:@(argv[1]) atomically:[@(argv[3]) isEqual:@"atomic"] encoding:NSUTF8StringEncoding error:nil] ? 0 : 1;
			}

			NSCAssert(argc == 2, @"Pass a temporary directory");
			[NSUserDefaults.standardUserDefaults registerDefaults:@{ kSaveNotesToFolderPrefKey: @YES }];
			NSString* path = [[RFAccount notesFolder] stringByAppendingPathComponent:@"101.md"];
			MBNotesDatabase* db = [MBNotesDatabase new];
			MBNote* note = [MBNote new];
			note.noteID = @101;
			note.notebookID = @5;
			note.isEncrypted = YES;
			note.text = @"Original";
			NSCAssert([db saveNotes:@[note]], @"Initial download");

			__block NSInteger changes = 0;
			MBNotesFolder* folder = [[MBNotesFolder alloc] initWithChangeHandler:^(NSNumber* noteID) {
				NSCAssert([noteID isEqual:@101], @"Ignore unrelated files");
				NSString* text = [MBNotesFolder textForNoteID:noteID];
				if (text) {
					NSCAssert([db saveLocalText:text forNoteID:noteID modifiedAt:[NSDate date]], @"Persist a local change");
					changes++;
				}
			}];
			NSCAssert(folder, @"Start the stream");
			[folder reconcileNotes:@[note]];
			flushFiles();
			NSCAssert([[MBNotesFolder textForNoteID:@101] isEqual:note.text], @"Initial Markdown snapshot");
			[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.55]];
			NSCAssert(changes == 0, @"Own exports never trigger imports");

			edit([path stringByAppendingString:@".bak"], @"Backup", YES);
			edit(path, @"# Direct\n\nHello 📚", NO);
			waitForChange(^BOOL{ return [[db noteWithID:@101].text hasPrefix:@"# Direct"]; });
			edit(path, @"Replaced", YES);
			waitForChange(^BOOL{ return [[db noteWithID:@101].text isEqual:@"Replaced"]; });
			[folder reconcileNotes:@[note]];
			flushFiles();
			NSCAssert([[MBNotesFolder textForNoteID:@101] isEqual:@"Replaced"], @"A queued snapshot cannot undo a newer external edit");

			[db close];
			NSCAssert([db open], @"Reopen the real SQLite file");
			note.text = @"Other device";
			note.attachedBookISBN = @"123";
			NSCAssert([db saveNotes:@[note]], @"Fresh server page");
			NSCAssert([note.text isEqual:@"Replaced"] && [[db noteWithID:@101].text isEqual:note.text], @"Local content persists across refresh and restart");
			NSCAssert([[[db noteWithID:@101] attachedBookISBN] isEqual:@"123"], @"Refresh metadata normally");

			note.text = @"Saved in Micro.blog";
			[MBNotesDatabase cacheSavedNote:note];
			flushFiles();
			NSCAssert([[MBNotesFolder textForNoteID:@101] isEqual:note.text], @"Update the existing file");
			note.text = @"New server text";
			NSCAssert([db saveNotes:@[note]] && [note.text isEqual:@"New server text"], @"Remote edits resume after saving in the app");
			[folder reconcileNotes:@[note]];
			flushFiles();
			NSCAssert([[MBNotesFolder textForNoteID:@101] isEqual:note.text], @"Export remote text");

			// Write from the test process so that only reconciliation can detect the missed edit.
			[@"Missed edit" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
			[folder reconcileNotes:@[note]];
			flushFiles();
			waitForChange(^BOOL{ return [[db noteWithID:@101].text isEqual:@"Missed edit"]; });
			NSCAssert([[MBNotesFolder textForNoteID:@101] isEqual:@"Missed edit"], @"A refresh cannot overwrite a changed file");

			[@"Conflicting text" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
			note.text = @"App edit";
			[MBNotesDatabase cacheSavedNote:note];
			flushFiles();
			NSCAssert([[MBNotesFolder textForNoteID:@101] isEqual:@"App edit"], @"Save the acknowledged app edit");
			BOOL found_conflict = NO;
			for (NSString* file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:[RFAccount notesFolder] error:nil]) {
				if ([file hasPrefix:@"101 (conflict "]) {
					NSString* backup = [[RFAccount notesFolder] stringByAppendingPathComponent:file];
					found_conflict = [[NSString stringWithContentsOfFile:backup encoding:NSUTF8StringEncoding error:nil] isEqual:@"Conflicting text"];
				}
			}
			NSCAssert(found_conflict, @"Keep conflicting edits");
			[MBNotesFolder removeFileForNoteID:@101];
			flushFiles();
			NSCAssert(![NSFileManager.defaultManager fileExistsAtPath:path] && ![db markdownDigestForNoteID:@101], @"Delete Markdown and tracking state");

			[NSFileManager.defaultManager createSymbolicLinkAtPath:path withDestinationPath:[path stringByAppendingString:@".bak"] error:nil];
			NSCAssert(![MBNotesFolder textForNoteID:@101], @"Ignore symlinks");
			[NSUserDefaults.standardUserDefaults registerDefaults:@{ kSaveNotesToFolderPrefKey: @NO }];
			[MBNotesFolder saveText:@"Disabled" forNoteID:@102];
			flushFiles();
			NSCAssert(![NSFileManager.defaultManager fileExistsAtPath:[[RFAccount notesFolder] stringByAppendingPathComponent:@"102.md"]], @"Respect the folder preference");
			[db close];
			NSLog(@"Notes folder tests passed.");
		}
		return 0;
	}
OBJC

Dir.mktmpdir('microblog-notes-folder-') do |directory|
	path = File.join(directory, 'test.m')
	db_path = File.join(directory, 'database.m')
	binary = File.join(directory, 'test')
	File.write(path, source)
	File.write(db_path, db)
	files = [path, db_path, File.join(root, 'Source/MBNotesFolder.m'), *Dir[File.join(fmdb, '*.m')]]
	abort 'Compilation failed' unless system('xcrun', 'clang', '-fobjc-arc', '-framework', 'Cocoa', '-framework', 'CoreServices', '-lsqlite3', "-I#{fmdb}", "-I#{root}/Source", *files, '-o', binary)
	abort 'Notes folder tests failed' unless system(binary, directory)
end
