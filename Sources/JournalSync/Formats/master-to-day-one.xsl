<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="xml" encoding="UTF-8"/>
  <xsl:template match="/records">
    <dayOne><xsl:apply-templates select="record"/></dayOne>
  </xsl:template>
  <xsl:template match="record">
    <entry>
      <xsl:if test="@destinationID"><xsl:attribute name="id"><xsl:value-of select="@destinationID"/></xsl:attribute></xsl:if>
      <xsl:copy-of select="@date | @syncID | @expectedRevision"/>
      <xsl:copy-of select="title"/>
      <text><xsl:value-of select="body"/></text>
      <xsl:if test="bookmark"><starred><xsl:value-of select="bookmark"/></starred></xsl:if>
      <xsl:if test="@platform = 'day-one'"><xsl:copy-of select="native"/></xsl:if>
    </entry>
  </xsl:template>
</xsl:stylesheet>
