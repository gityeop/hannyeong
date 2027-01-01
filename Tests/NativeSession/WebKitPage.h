#import "NativeTextView.h"
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN
/// A real WebKit page in a window that is never shown. Its input context contacts no input method:
/// the test has already given the key to the session and passes on what the session answered.
@interface WebKitPage : WKWebView
@property (nonatomic) BOOL keyHandled;
@end

/// Gives the page to `CompositionSession` the way InputMethodKit does, waiting for each answer.
@interface WebKitPageClient : NSObject <IMKTextInput>
@property (nonatomic, strong) WebKitPage *page;
/// Stands in for an app that takes the same text calls but lists other attributes.
@property (nonatomic, copy, nullable) NSArray<NSString *> *attributes;
@end
NS_ASSUME_NONNULL_END
