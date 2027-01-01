#import "WebKitPage.h"

@interface NSObject (WebKitAsyncTextInput)
- (void)selectedRangeWithCompletionHandler:(void (^)(NSRange))completion;
- (void)attributedSubstringForProposedRange:(NSRange)range completionHandler:(void (^)(NSAttributedString *, NSRange))completion;
@end

@interface WebKitPageContext : NSTextInputContext
@property (nonatomic, weak) WebKitPage *page;
@end
@implementation WebKitPageContext
- (void)activate {}
- (void)deactivate {}
- (void)discardMarkedText {}
- (BOOL)handleEvent:(NSEvent *)event { return NO; }
- (void)handleEventByInputMethod:(NSEvent *)event completionHandler:(void (^)(BOOL))completion { completion(self.page.keyHandled); }
- (BOOL)handleEventByKeyboardLayout:(NSEvent *)event {
    SEL command = event.keyCode == 36 ? @selector(insertNewline:) : event.keyCode != 51 ? nil :
        event.modifierFlags & NSEventModifierFlagOption ? @selector(deleteWordBackward:) : @selector(deleteBackward:);
    if (command) [(id<NSTextInputClient>)self.page doCommandBySelector:command];
    else [(id<NSTextInputClient>)self.page insertText:event.characters replacementRange:NSMakeRange(NSNotFound, 0)];
    return YES;
}
@end

@implementation WebKitPage {
    WebKitPageContext *_context;
}
- (NSTextInputContext *)inputContext {
    if (!_context) {
        _context = [[WebKitPageContext alloc] initWithClient:(id<NSTextInputClient>)self];
        _context.page = self;
    }
    return _context;
}
// WebKit asks for its superclass's context when it interprets a key.
- (NSTextInputContext *)_web_superInputContext { return self.inputContext; }
@end

static BOOL waitFor(BOOL *done) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!*done && limit.timeIntervalSinceNow > 0) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    return *done;
}

@implementation WebKitPageClient
- (NSRange)selectedRange {
    __block BOOL done = NO;
    __block NSRange range = NSMakeRange(NSNotFound, 0);
    [(id)self.page selectedRangeWithCompletionHandler:^(NSRange value) { range = value; done = YES; }];
    waitFor(&done);
    return range;
}
- (NSString *)stringFromRange:(NSRange)range actualRange:(NSRangePointer)actualRange {
    __block BOOL done = NO;
    __block NSString *text = nil;
    __block NSRange actual = NSMakeRange(NSNotFound, 0);
    [(id)self.page attributedSubstringForProposedRange:range completionHandler:^(NSAttributedString *value, NSRange found) {
        text = value.string; actual = found; done = YES;
    }];
    waitFor(&done);
    *actualRange = actual;
    return text;
}
- (void)insertText:(id)text replacementRange:(NSRange)range {
    [(id<NSTextInputClient>)self.page insertText:text replacementRange:range];
}
- (void)setMarkedText:(id)text selectionRange:(NSRange)selection replacementRange:(NSRange)range {
    [(id<NSTextInputClient>)self.page setMarkedText:text selectedRange:selection replacementRange:range];
}
- (NSRange)markedRange { return NSMakeRange(NSNotFound, 0); }
- (NSArray *)validAttributesForMarkedText {
    return self.attributes ?: [(id<NSTextInputClient>)self.page validAttributesForMarkedText];
}
- (NSString *)bundleIdentifier { return @"com.yeop.hannyeong.tests.page"; }
@end
