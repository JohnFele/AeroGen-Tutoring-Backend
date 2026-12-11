export function sendPrivatePdf(res,reportId,bytes){
 res.set({'Cache-Control':'private, no-store','X-Content-Type-Options':'nosniff','Content-Security-Policy':"sandbox; default-src 'none'",'Referrer-Policy':'no-referrer'});
 res.vary('Authorization');res.attachment('aerogen-learning-'+reportId+'.pdf');res.type('application/pdf');return res.send(bytes);
}
