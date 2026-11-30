const {test}=require('node:test'),assert=require('node:assert/strict');
const {isSupportedInviteEmail}=require('../lib/club-invite-email.ts');
test('ASCII dot-atom とPunycode、境界および非対応形式',()=>{
 for(const v of ['a@example.com','First.Last+tag@example.co.jp','user@xn--e1afmkfd.xn--p1ai'])assert.equal(isSupportedInviteEmail(v),true,v);
 for(const v of ['K@example.com','İ@example.com','利用者@example.com','a@例え.jp','a..b@example.com','.a@example.com','a@example..com','a@-test.com','a@test-.com','a@localhost','a b@example.com','a\r\n@example.com','a'.repeat(65)+'@example.com','a@'+'x'.repeat(64)+'.com'])assert.equal(isSupportedInviteEmail(v),false,v);
});

test("画面とAPIの外側空白処理後も非ASCII原文を拒否しASCIIの大文字とPunycodeを許可",()=>{for(const value of [" \tK@example.com ","  İ@example.com  "])assert.equal(isSupportedInviteEmail(value.trim()),false);assert.equal(isSupportedInviteEmail("\u00a0 \tUSER@XN--E1AFMKFD.XN--P1AI\n\ufeff".trim()),true)});
