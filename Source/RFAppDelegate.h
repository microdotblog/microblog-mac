//
//  AppDelegate.h
//  Snippets for Mac
//
//  Created by Manton Reece on 9/20/15.
//  Copyright © 2015 Riverfold Software. All rights reserved.
//

#import <Cocoa/Cocoa.h>

@class RFTimelineController;
@class RFWelcomeController;
@class RFPreferencesController;
@class RFInstagramController;
@class MBGlassController;
@class MBBlogImportController;
@class RFExportController;
@class RFBookmarkController;
@class MBPreviewController;
@class MBEditTagsController;
@class MBAllTagsController;
@class MBLogsController;
@class MBInfoController;
@class MBCollectionsController;
@class MBAboutController;
@class MBBackupsController;
@class MBDistributedWorkController;
@class MBStatsController;
@class RFPostController;

@interface RFAppDelegate : NSObject <NSApplicationDelegate, NSMenuItemValidation>

@property (strong, nonatomic) RFTimelineController* timelineController;
@property (strong, nonatomic) RFWelcomeController* welcomeController;
@property (strong, nonatomic) RFPreferencesController* prefsController;
@property (strong, nonatomic) RFInstagramController* instagramController;
@property (strong, nonatomic) MBGlassController* glassController;
@property (strong, nonatomic) MBBlogImportController* blogImportController;
@property (strong, nonatomic) RFExportController* exportController;
@property (strong, nonatomic) RFBookmarkController* bookmarkController;
@property (strong, nonatomic) MBPreviewController* previewController;
@property (strong, nonatomic) MBEditTagsController* editTagsController;
@property (strong, nonatomic) MBAllTagsController* allTagsController;
@property (strong, nonatomic) MBLogsController* logsController;
@property (strong, nonatomic) MBInfoController* infoController;
@property (strong, nonatomic) MBCollectionsController* collectionsController;
@property (strong, nonatomic) MBAboutController* aboutController;
@property (strong, nonatomic) MBBackupsController* backupsController;
@property (strong, nonatomic) MBDistributedWorkController* distributedWorkController;
@property (strong, nonatomic) MBStatsController* statsController;
@property (strong, nonatomic) NSMutableArray* postWindows; // RFPostWindowController
@property (strong, nonatomic) NSMutableArray* photoWindows; // RFPhotoZoomController

- (IBAction) newBookmark:(id)sender;
- (IBAction) newNote:(id)sender;
- (IBAction) dictateNote:(id)sender;
- (void) showPostWithMarkdown:(NSString *)markdown;
- (void) showPostController:(RFPostController *)controller;

@end
