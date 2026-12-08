#ifndef FREESHIAMY_IME_H
#define FREESHIAMY_IME_H

#import <AppKit/AppKit.h>
#import <InputMethodKit/InputMethodKit.h>
#include "../CFreeShiAMyCore/include/freeshiamy_core.h"

@class FreeShiAMyInputController;

typedef struct {
    NSString *__unsafe_unretained text;
    NSString *__unsafe_unretained pronunciation;
    NSString *__unsafe_unretained shortestCode;
    NSString *__unsafe_unretained allCodes;
    BOOL hasMoreCodes;
    BOOL expanded;
    BOOL highlighted;
} FSZhuyinRow;

@interface CandidatePanel : NSPanel
+ (instancetype)shared;

- (void)showCandidates:(NSArray<NSString *> *)texts
       selectableCount:(NSInteger)selectableCount
      highlightedIndex:(NSInteger)highlightedIndex
                  code:(NSString *)code
       pageDescription:(NSString *)pageDescription
              codeHint:(NSString *)codeHint
          isPracticing:(BOOL)isPracticing
               atCaret:(NSRect)caret
                 owner:(FreeShiAMyInputController *)owner;

- (void)showZhuyinLookupWithHeading:(NSString *)heading
                          toneLabel:(NSString *)toneLabel
                              rows:(const FSZhuyinRow *)rows
                          rowCount:(NSInteger)rowCount
                            status:(NSString *)status
                   pageDescription:(NSString *)pageDescription
                           atCaret:(NSRect)caret
                             owner:(FreeShiAMyInputController *)owner;

- (void)showMessage:(NSArray<NSString *> *)lines
            heading:(NSString *)heading
            atCaret:(NSRect)caret
              owner:(FreeShiAMyInputController *)owner;

- (void)hideForOwner:(FreeShiAMyInputController *)owner;
@end

@interface FreeShiAMyInputController : IMKInputController
- (void)panelDidSelectIndex:(NSInteger)index;
- (void)panelDidToggleCodesAtIndex:(NSInteger)index;
- (void)panelDidSelectFirstTone;
@end

FSDict *fs_shared_dictionary(void);

#endif /* FREESHIAMY_IME_H */
