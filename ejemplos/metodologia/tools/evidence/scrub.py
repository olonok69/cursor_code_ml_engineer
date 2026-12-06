import re

_PATTERNS = [
    # SigV4 presigned query (S3/botocore may write the parameters in either case)
    (re.compile(r"\?X-Amz-[^\s'\"<>]*", re.I), "?<presigned-signature-removed>"),
    (re.compile(r"X-Amz-(Credential|Signature|Security-Token)=[^\s&'\"<>]*", re.I), r"X-Amz-\1=<removed>"),
    # SigV2 presigned query: ?AWSAccessKeyId=…&Signature=…&Expires=…
    (re.compile(r"\?AWSAccessKeyId=[^\s'\"<>]*", re.I), "?<presigned-signature-removed>"),
    (re.compile(r"\b(AWSAccessKeyId|Signature)=[^\s&'\"<>]*"), r"\1=<removed>"),
    (re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"), "<access-key-removed>"),
]


def scrub(text: str) -> str:
    for pattern, replacement in _PATTERNS:
        text = pattern.sub(replacement, text)
    return text
