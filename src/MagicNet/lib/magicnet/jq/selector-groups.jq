# Keep only group choices explicitly attached to the primary selector.
# The built-in automatic group is generated separately with the current nodes.
def proxy_group_choices($proxy; $outbounds):
  [$outbounds[] | select(.type == "selector" or .type == "urltest") | .tag] as $groups
  | [$proxy.outbounds[]? | select(. != "proxy" and . != "proxy-auto")
      | . as $tag | select($groups | index($tag) != null)];
