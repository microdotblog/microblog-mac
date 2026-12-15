//
//  RFPreferencesController.h
//  Snippets
//
//  Created by Manton Reece on 10/12/17.
//  Copyright © 2017 Riverfold Software. All rights reserved.
//

#import <Cocoa/Cocoa.h>

@class RFAccount;
@class RFWordpressController;

@interface RFPreferencesController : NSWindowController <NSTextFieldDelegate, NSCollectionViewDelegate, NSCollectionViewDataSource>

@property (strong, nonatomic) IBOutlet NSToolbar* toolbar;
@property (strong, nonatomic) IBOutlet NSView* generalPane;
@property (strong, nonatomic) IBOutlet NSView* notesPane;
@property (strong, nonatomic) IBOutlet NSView* backupPane;
@property (strong, nonatomic) IBOutlet NSView* robotsPane;

@property (strong, nonatomic) IBOutlet NSTextField* messageField;
@property (strong, nonatomic) IBOutlet NSBox* messageHeader;
@property (strong, nonatomic) IBOutlet NSLayoutConstraint* messageTopConstraint;

@property (strong, nonatomic) IBOutlet NSButton* publishHostedBlog;
@property (strong, nonatomic) IBOutlet NSButton* publishWordPressBlog;
@property (strong, nonatomic) IBOutlet NSButton* websiteReturnButton;
@property (strong, nonatomic) IBOutlet NSTextField* websiteField;
@property (strong, nonatomic) IBOutlet NSProgressIndicator* websiteProgressSpinner;
@property (strong, nonatomic) IBOutlet NSTextField *postFormatField;
@property (strong, nonatomic) IBOutlet NSPopUpButton* postFormatPopup;
@property (strong, nonatomic) IBOutlet NSTextField *categoryField;
@property (strong, nonatomic) IBOutlet NSPopUpButton* categoryPopup;
@property (strong, nonatomic) IBOutlet NSPopUpButton* textSizePopup;
@property (strong, nonatomic) IBOutlet NSCollectionView* accountsCollectionView;
@property (strong, nonatomic) IBOutlet NSBox* wordPressSeparatorLine;
@property (strong, nonatomic) IBOutlet NSTextField* dayOneJournalNameField;
@property (strong, nonatomic) IBOutlet NSButton* dayOneReturnButton;

@property (strong, nonatomic) IBOutlet NSButton* notesFolderCheckbox;
@property (strong, nonatomic) IBOutlet NSButton* notesCloudCheckbox;
@property (strong, nonatomic) IBOutlet NSButton* showNotesKeyButton;
@property (strong, nonatomic) IBOutlet NSTextField* notesKeyField;
@property (strong, nonatomic) IBOutlet NSImageView* qrCodeView;
@property (strong, nonatomic) IBOutlet NSTextField* qrCodeArrow;
@property (strong, nonatomic) IBOutlet NSTextField* qrCodeInfo;

@property (strong, nonatomic) IBOutlet NSButton* backupFolderCheckbox;
@property (strong, nonatomic) IBOutlet NSProgressIndicator* backupProgressBar;
@property (strong, nonatomic) IBOutlet NSTextField* backupDateField;
@property (strong, nonatomic) IBOutlet NSTextField* backupStatusField;
@property (strong, nonatomic) IBOutlet NSButton* backupCancelButton;
@property (strong, nonatomic) IBOutlet NSTextField* backupRecentsField;
@property (strong, nonatomic) IBOutlet NSPopUpButton* backupRecentsPopup;
@property (strong, nonatomic) IBOutlet NSTextField* backupBarHelpField;

@property (strong, nonatomic) IBOutlet NSButton* robotsCheckbox;
@property (strong, nonatomic) IBOutlet NSButton* robotsGlobalCheckbox;
@property (strong, nonatomic) IBOutlet NSTextField* robotsStatusField;
@property (strong, nonatomic) IBOutlet NSProgressIndicator* downloadModelProgressBar;
@property (strong, nonatomic) IBOutlet NSTextField* downloadModelStatusField;
@property (strong, nonatomic) IBOutlet NSTextField* downloadModelRemainingField;
@property (strong, nonatomic) IBOutlet NSProgressIndicator* robotsGlobalSpinner;
@property (assign, nonatomic, readonly) NSUInteger aiSettingsRequestID;

@property (strong, nonatomic) RFWordpressController* wordpressController;
@property (assign, nonatomic) BOOL hasShownWindow;
@property (assign, nonatomic) BOOL hasLoadedCategories;
@property (assign, nonatomic) BOOL isShowingWordPressMenus;
@property (strong, nonatomic) NSArray* accounts; // RFAccount
@property (strong, nonatomic) RFAccount* selectedAccount;

- (void) showMessage:(NSString *)message;
- (void) refreshAccountSettingsIfNeeded;
- (void) recordAIRefreshForUsername:(NSString *)username;

@end
